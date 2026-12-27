const std = @import("std");
const base = @import("mutual_base");
const types = @import("mutual_types");
const nir = @import("mutual_nir");
const origin_mod = @import("origin.zig");
const liveness_mod = @import("liveness.zig");

const BitSet = base.BitSet;
const DiagnosticBag = base.DiagnosticBag;

pub const AccessKind = enum { read, shared_borrow, write, exclusive_borrow, move_or_drop, scope_end };

/// Origins are not point-sensitive, and a loan is keyed by its creation point rather than by run-time
/// instance. A loan can therefore only be live at a point its creation may precede: later in the same
/// block, or in a block reachable from it (around a loop back edge, that includes its own point).
const Scope = struct {
    block_of: []u32,
    reach: base.DenseBitMatrix,

    fn init(gpa: std.mem.Allocator, f: *const nir.NirFn) !Scope {
        var n: usize = 0;
        for (f.blocks) |blk| n += blk.stmts.len + 1;
        const block_of = try gpa.alloc(u32, n);
        errdefer gpa.free(block_of);
        for (f.blocks, 0..) |blk, bi| {
            for (blk.stmts) |st| block_of[st.point] = @intCast(bi);
            block_of[blk.terminator.point] = @intCast(bi);
        }
        var reach = try base.DenseBitMatrix.initEmpty(gpa, f.blocks.len, f.blocks.len);
        errdefer reach.deinit(gpa);
        var stack: std.ArrayList(u32) = .empty;
        defer stack.deinit(gpa);
        for (0..f.blocks.len) |b| {
            try stack.appendSlice(gpa, f.succ_csr.slice(b));
            while (stack.pop()) |x| if (!reach.isSet(b, x)) {
                reach.set(b, x);
                try stack.appendSlice(gpa, f.succ_csr.slice(x));
            };
        }
        return .{ .block_of = block_of, .reach = reach };
    }

    fn deinit(self: *Scope, gpa: std.mem.Allocator) void {
        gpa.free(self.block_of);
        self.reach.deinit(gpa);
    }

    /// Keep only the loans whose creation may have happened before point `q`.
    fn filter(self: *const Scope, origin_res: *const origin_mod.OriginResult, q: nir.StmtPoint, loans: *BitSet) void {
        for (origin_res.loans, 0..) |loan, id| {
            if (loan.kind != .concrete or !loans.isSet(id)) continue;
            const c = loan.kind.concrete.creation_point;
            const a = self.block_of[c];
            const b = self.block_of[q];
            if (!((a == b and c < q) or self.reach.isSet(a, b))) loans.unset(id);
        }
    }
};

pub fn checkConflicts(gpa: std.mem.Allocator, mod: *const nir.NirModule, f: *const nir.NirFn, origin_res: *const origin_mod.OriginResult, live_res: *const liveness_mod.LivenessResult, summaries: []const types.FnSummary, interner: *const base.Interner, diags: *DiagnosticBag) !void {
    // A disjoint content split may reborrow the iterator to obtain the next piece.
    var splits = try BitSet.initEmpty(gpa, f.locals.len);
    defer splits.deinit(gpa);
    for (f.blocks) |blk| for (blk.stmts) |st| if (st.kind == .call and st.kind.call.callee == .direct) {
        const call = st.kind.call;
        for (summaries[call.callee.direct.index()].ret.items) |ret| {
            if (!ret.disjoint or ret.slot != .content or ret.slot.content >= call.args.len) continue;
            const arg = call.args[ret.slot.content].place() orelse continue;
            if (arg.root == .local and arg.projs.len == 0) splits.set(arg.root.local.index());
        }
    };
    const vc = live_res.viewCount();
    var live_views = try BitSet.initEmpty(gpa, vc);
    defer live_views.deinit(gpa);
    var live_loans = try BitSet.initEmpty(gpa, origin_res.loans.len);
    defer live_loans.deinit(gpa);
    var reserved = try BitSet.initEmpty(gpa, f.locals.len);
    defer reserved.deinit(gpa);
    var borrow_loans = try BitSet.initEmpty(gpa, origin_res.loans.len);
    defer borrow_loans.deinit(gpa);
    var scope = try Scope.init(gpa, f);
    defer scope.deinit(gpa);

    const ReservedBorrow = struct { place: nir.Place, point: nir.StmtPoint };
    const borrows = try gpa.alloc(?ReservedBorrow, f.locals.len);
    defer gpa.free(borrows);
    @memset(borrows, null);
    for (f.blocks) |blk| for (blk.stmts) |st| if (st.kind == .assign) {
        const a = st.kind.assign;
        if (a.rvalue != .borrow or !a.rvalue.borrow.two_phase or a.dest.root != .local or a.dest.projs.len != 0) continue;
        const slot = &borrows[a.dest.root.local.index()];
        if (slot.* == null) slot.* = .{ .place = a.rvalue.borrow.place, .point = st.point };
    };

    const OpCtx = struct {
        gpa: std.mem.Allocator,
        mod: *const nir.NirModule,
        f: *const nir.NirFn,
        live_loans: BitSet,
        origin_res: *const origin_mod.OriginResult,
        reserved: BitSet,
        span: base.Span,
        interner: *const base.Interner,
        diags: *DiagnosticBag,
        fn at(c: @This(), reach: *const Scope, live: *const liveness_mod.LivenessResult, views: BitSet, site: anytype) @This() {
            var ctx = c;
            ctx.span = site.span;
            computeLiveLoans(c.f, c.origin_res, live, views, null, &ctx.live_loans);
            reach.filter(c.origin_res, site.point, &ctx.live_loans);
            return ctx;
        }

        fn argument(c: @This(), op: nir.Operand) !void {
            try c.accessOperand(op, true);
        }
        fn go(c: @This(), op: nir.Operand) !void {
            try c.accessOperand(op, false);
        }
        fn accessOperand(c: @This(), op: nir.Operand, is_argument: bool) !void {
            const p = op.place() orelse return;
            const moved_view = op == .move and p.root == .local and c.f.getLocal(p.root.local).is_view and movesView(c.mod, c.f, p);
            // Moving a whole view is a read of the local; moving a view out of a field of one (`h.r`)
            // takes it out of that field, so borrows of `*h.r` must be dead.
            const ak: AccessKind = if (op == .move and (!(p.root == .local and c.f.getLocal(p.root.local).is_view) or (moved_view and p.projs.len > 0))) .move_or_drop else .read;
            try checkAccess(c.gpa, c.mod, c.f, p, ak, c.live_loans, c.origin_res, c.reserved, null, c.span, c.interner, c.diags);
            // Handing over a `&mut` kept in a field (`w(h.r)`) is the same exclusive use as `w(&mut *h.r)`.
            const field_mut_ref = moved_view and p.projs.len > 0 and mutRefInner(c.mod, c.f, p) != null;
            if (field_mut_ref) {
                const projs = try c.gpa.alloc(nir.Projection, p.projs.len + 1);
                defer c.gpa.free(projs);
                @memcpy(projs[0..p.projs.len], p.projs);
                projs[p.projs.len] = .deref;
                try checkAccess(c.gpa, c.mod, c.f, .{ .root = p.root, .projs = projs }, .write, c.live_loans, c.origin_res, c.reserved, null, c.span, c.interner, c.diags);
            }
            const hands_over_view = if (is_argument and p.root == .local and c.mod.type_arena != null) blk: {
                const arena = c.mod.type_arena.?;
                const ty = c.mod.placeType(arena, c.f, p);
                break :blk arena.isViewKind(ty) and arena.passModeOf(ty) != .shared_view;
            } else false;
            if ((moved_view and !field_mut_ref) or hands_over_view) try checkViewContents(c.gpa, c.mod, c.f, p.root.local, c.live_loans, c.origin_res, c.reserved, c.span, c.interner, c.diags);
        }
    };

    const ops = OpCtx{ .gpa = gpa, .mod = mod, .f = f, .live_loans = live_loans, .origin_res = origin_res, .reserved = reserved, .span = .dummy, .interner = interner, .diags = diags };
    for (f.blocks, 0..) |blk, bi| {
        if (vc > 0) live_views.copyFrom(live_res.live_out.row(bi));
        reserved.clearAll();
        switch (blk.terminator.kind) {
            .return_val => |rv| {
                if (rv) |op| try checkReturnOrigin(gpa, f, op, origin_res, blk.terminator.span, diags);
                try checkParamContentEscape(gpa, f, origin_res, blk.terminator.span, diags);
                if (rv) |op| liveness_mod.markOp(live_res.local_to_view, op, &live_views);
            },
            .tail_call => |tc| {
                if (origin_mod.returnOrigin(f, origin_res.content_vars, blk.terminator)) |ro| try checkOriginVarReturnBounds(gpa, f, ro, origin_res, blk.terminator.span, diags);
                try checkParamContentEscape(gpa, f, origin_res, blk.terminator.span, diags);
                liveness_mod.markCallee(f, live_res.local_to_view, tc.callee, &live_views);
                for (tc.args) |a| liveness_mod.markOp(live_res.local_to_view, a, &live_views);
                const ctx = ops.at(&scope, live_res, live_views, blk.terminator);
                for (tc.args) |op| try ctx.argument(op);
            },
            .branch => |br| liveness_mod.markOp(live_res.local_to_view, br.cond, &live_views),
            .switch_int => |sw| liveness_mod.markOp(live_res.local_to_view, sw.discr, &live_views),
            .goto, .abort => {},
        }

        var i = blk.stmts.len;
        while (i > 0) {
            i -= 1;
            const stmt = blk.stmts[i];
            // All arguments coexist at entry to the call, including their last uses.
            const step: enum { before, after, none } = if (vc == 0) .none else if (stmt.kind == .call) .before else .after;
            if (step == .before) liveness_mod.stepStmtBackward(f, stmt, live_res.local_to_view, &live_views);
            const ctx = ops.at(&scope, live_res, live_views, stmt);
            switch (stmt.kind) {
                .activate_two_phase => |lid| {
                    // The reserved place comes from the borrow itself: one made through a view has no
                    // concrete loan of its own, but activating it is still an exclusive use of that place.
                    if (splits.isSet(lid.index())) excludeSplitPieces(origin_res, lid, &live_loans);
                    if (borrows[lid.index()]) |rb|
                        try checkAccess(gpa, mod, f, rb.place, .exclusive_borrow, live_loans, origin_res, reserved, rb.point, stmt.span, interner, diags);
                    reserved.set(lid.index());
                },
                .assign => |a| {
                    if (a.dest.root == .local) try checkAccess(gpa, mod, f, a.dest, .write, live_loans, origin_res, reserved, null, stmt.span, interner, diags);
                    try a.rvalue.forOperands(ctx, OpCtx.go);
                    // Making a borrow is checked before it exists: the destination it overwrites is dead,
                    // and a loan from this same point is live only if another view still holds the
                    // instance made on an earlier loop iteration.
                    if (a.rvalue == .borrow or a.rvalue == .reborrow) {
                        const dest_local: ?nir.NirLocalId = if (a.dest.root == .local and a.dest.projs.len == 0) a.dest.root.local else null;
                        computeLiveLoans(f, origin_res, live_res, live_views, dest_local, &borrow_loans);
                        scope.filter(origin_res, stmt.point, &borrow_loans);
                        if (dest_local) |id| if (splits.isSet(id.index())) excludeSplitPieces(origin_res, id, &borrow_loans);
                    }
                    switch (a.rvalue) {
                        .borrow => |br| if (br.two_phase and a.dest.root == .local) reserved.unset(a.dest.root.local.index()) else try checkAccess(gpa, mod, f, br.place, if (br.kind == .shared) .shared_borrow else .exclusive_borrow, borrow_loans, origin_res, reserved, null, stmt.span, interner, diags),
                        .reborrow => |rb| try checkAccess(gpa, mod, f, rb.place, if (rb.kind == .shared) .shared_borrow else .exclusive_borrow, borrow_loans, origin_res, reserved, null, stmt.span, interner, diags),
                        .len_of => |p| try checkAccess(gpa, mod, f, p, .read, live_loans, origin_res, reserved, null, stmt.span, interner, diags),
                        else => {},
                    }
                },
                .call => |c| {
                    for (c.args) |op| {
                        var arg_ctx = ctx;
                        if (op.place()) |p| if (p.root == .local and splits.isSet(p.root.local.index())) {
                            borrow_loans.copyFrom(live_loans);
                            excludeSplitPieces(origin_res, p.root.local, &borrow_loans);
                            arg_ctx.live_loans = borrow_loans;
                        };
                        try arg_ctx.argument(op);
                    }
                    // Calling a function value reads it, a `mut` call uses it exclusively, a `once` call moves it.
                    if (c.callee == .value) switch (c.callee.value.kind) {
                        .fn_shared => try OpCtx.go(ctx, .{ .copy = c.callee.value.place }),
                        .fn_mut => try checkAccess(gpa, mod, f, c.callee.value.place, .exclusive_borrow, live_loans, origin_res, reserved, null, stmt.span, interner, diags),
                        .fn_once => try OpCtx.go(ctx, .{ .move = c.callee.value.place }),
                    };
                },
                .drop => |dr| try checkAccess(gpa, mod, f, nir.Place.local(dr.local), .move_or_drop, live_loans, origin_res, reserved, null, stmt.span, interner, diags),
                .scope_end => |lid| if (!(f.getLocal(lid).is_param and f.getLocal(lid).is_view))
                    try checkAccess(gpa, mod, f, nir.Place.local(lid), .scope_end, live_loans, origin_res, reserved, null, stmt.span, interner, diags),
                .box_unbox => |bu| {
                    // Rule 29: `*b` reads, writes and borrows in place; moving the contents out is `unbox(b)`.
                    if (bu.implicit) {
                        try diags.addError(gpa, .use_of_moved_value, stmt.span, "cannot move out of a Box by dereferencing it; use `unbox`", .{});
                    }
                    try checkAccess(gpa, mod, f, nir.Place.local(bu.src), .move_or_drop, live_loans, origin_res, reserved, null, stmt.span, interner, diags);
                },
                .nop => {},
            }
            if (step == .after) liveness_mod.stepStmtBackward(f, stmt, live_res.local_to_view, &live_views);
        }
    }
}

fn excludeSplitPieces(origins: *const origin_mod.OriginResult, local: nir.NirLocalId, live: *BitSet) void {
    const contents = origins.content_vars[local.index()];
    if (contents == .none) return;
    const roots = origins.origin_mat.row(contents.index());
    var it = live.iterator();
    while (it.next()) |id| if (origins.loans[id].disjoint_tag) |tag| {
        if (roots.isSet(tag.root_loan)) live.unset(id);
    };
}

fn computeLiveLoans(f: *const nir.NirFn, origin_res: *const origin_mod.OriginResult, live_res: *const liveness_mod.LivenessResult, live_views: BitSet, exclude: ?nir.NirLocalId, out: *BitSet) void {
    out.clearAll();
    if (origin_res.loans.len == 0) return;
    var it = live_views.iterator();
    while (it.next()) |vi| {
        if (exclude != null and live_res.view_to_local[vi] == exclude.?) continue;
        const l = f.getLocal(live_res.view_to_local[vi]);
        if (l.origin_var != .none) _ = out.unionWith(origin_res.origin_mat.row(l.origin_var.index()));
        for (l.component_origins) |co| if (co != .none) {
            _ = out.unionWith(origin_res.origin_mat.row(co.index()));
        };
        // A live view keeps everything reachable through it live, not only its direct pointee.
        const c = origin_res.content_vars[live_res.view_to_local[vi].index()];
        if (c != .none) _ = out.unionWith(origin_res.origin_mat.row(c.index()));
    }
}

fn checkAccess(gpa: std.mem.Allocator, mod: *const nir.NirModule, f: *const nir.NirFn, place: nir.Place, access: AccessKind, live_loans: BitSet, origin_res: *const origin_mod.OriginResult, reserved: BitSet, ignore_pt: ?nir.StmtPoint, span: base.Span, interner: *const base.Interner, diags: *DiagnosticBag) !void {
    var conflict = try conflictingLoan(gpa, place, access, live_loans, origin_res, reserved, ignore_pt, null, null, null);
    // Past a view deref the place names a referent, not the root local: check it against every loan the
    // dereferenced view may hold (first level: that view's origin; deeper levels: the root's contents).
    if (conflict == null) {
        const vd = origin_mod.viewDerefs(mod, f, place);
        var anc: origin_mod.Ancestors = .empty;
        defer anc.deinit(gpa);
        levels: for (vd.idx[0..vd.n], 0..) |d, level| {
            const src = if (level > 0) origin_res.content_vars[place.root.local.index()] else origin_mod.viewOriginVar(f, place, d);
            if (src == .none) continue;
            var it = origin_res.origin_mat.row(src.index()).iterator();
            while (it.next()) |id| {
                const loan = origin_res.loans[id];
                const rest = place.projs[d + 1 ..];
                const target = try origin_mod.projectPlace(gpa, loan, rest);
                defer if (rest.len > 0) gpa.free(target.projs);
                anc.clearRetainingCapacity();
                try origin_mod.collectAncestors(gpa, origin_res.loans, loan.id, &anc);
                conflict = try conflictingLoan(gpa, target, access, live_loans, origin_res, reserved, ignore_pt, &anc, loan.id, loan.disjoint_tag);
                if (conflict != null) break :levels;
            }
        }
    }
    if (conflict) |kind| {
        const name = switch (place.root) {
            .local => |l| interner.resolve(f.getLocal(l).name),
            .static_var => |s| interner.resolve(mod.statics.items[s.index()].name),
        };
        try diags.addError(gpa, .borrow_conflict, span, "cannot perform `{s}` on `{s}` while a live {s} borrow overlaps it", .{ @tagName(access), name, if (kind == .shared) "shared" else "exclusive" });
    }
}

/// Handing over a view that holds exclusive loans in its contents (a `view type` value with a `&mut`
/// field) lets the receiver write through them, so it is an exclusive use of each of those loans:
/// borrows derived from them must be dead. A plain `&mut` argument is already an explicit reborrow.
/// The moved place is the whole view local, or a projection of it that is itself a view
/// (`h.r` with `r: &mut T`, or a nested `view type` field).
fn movesView(mod: *const nir.NirModule, f: *const nir.NirFn, p: nir.Place) bool {
    if (p.projs.len == 0) return true;
    const arena = mod.type_arena orelse return false;
    const rp = mod.resolvePlace(arena, f, p) orelse return false;
    return arena.isViewKind(rp.ty);
}

fn mutRefInner(mod: *const nir.NirModule, f: *const nir.NirFn, p: nir.Place) ?types.MonoTypeId {
    const arena = mod.type_arena orelse return null;
    const rp = mod.resolvePlace(arena, f, p) orelse return null;
    return switch (arena.getMono(rp.ty)) {
        .ref_ty => |r| if (r.kind == .exclusive) r.inner else null,
        else => null,
    };
}

/// For a projected field the check uses every exclusive loan the root holds, because a
/// local's held loans are not tracked per field; a holder with two `&mut` fields can be over-rejected.
fn checkViewContents(gpa: std.mem.Allocator, mod: *const nir.NirModule, f: *const nir.NirFn, local: nir.NirLocalId, live_loans: BitSet, origin_res: *const origin_mod.OriginResult, reserved: BitSet, span: base.Span, interner: *const base.Interner, diags: *DiagnosticBag) !void {
    const vl = f.getLocal(local);
    var held = try BitSet.initEmpty(gpa, origin_res.loans.len);
    defer held.deinit(gpa);
    for ([_]nir.OriginVarId{ vl.origin_var, origin_res.content_vars[local.index()] }) |ov| if (ov != .none) {
        _ = held.unionWith(origin_res.origin_mat.row(ov.index()));
    };
    for (vl.component_origins) |co| if (co != .none) {
        _ = held.unionWith(origin_res.origin_mat.row(co.index()));
    };
    var anc: origin_mod.Ancestors = .empty;
    defer anc.deinit(gpa);
    var it = held.iterator();
    while (it.next()) |id| {
        const loan = origin_res.loans[id];
        const place = try origin_mod.projectPlace(gpa, loan, &.{});
        switch (loan.kind) {
            .concrete => |c| if (c.borrow_kind == .shared) continue,
            .pseudo => {
                const param = f.getLocal(place.root.local);
                if (param.pass_mode == .shared_view or param.usage == .copy) continue;
            },
        }
        try origin_mod.collectAncestors(gpa, origin_res.loans, loan.id, &anc);
        // Loans the view itself holds (e.g. one derived from `loan` by `r := step(r)`) go with it.
        var hit = held.iterator();
        while (hit.next()) |hid| try anc.put(gpa, @intCast(hid), {});
        if (try conflictingLoan(gpa, place, .write, live_loans, origin_res, reserved, null, &anc, loan.id, loan.disjoint_tag)) |kind| {
            const name = switch (place.root) {
                .local => |l| interner.resolve(f.getLocal(l).name),
                .static_var => |sv| interner.resolve(mod.statics.items[sv.index()].name),
            };
            if (vl.name == .empty) return diags.addError(gpa, .borrow_conflict, span, "cannot pass a mutable view while a live {s} borrow derived from its contents overlaps `{s}`", .{ if (kind == .shared) "shared" else "exclusive", name });
            return diags.addError(gpa, .borrow_conflict, span, "cannot hand over `{s}` while a live {s} borrow derived from its contents overlaps `{s}`", .{ interner.resolve(f.getLocal(local).name), if (kind == .shared) "shared" else "exclusive", name });
        }
    }
}

fn conflictingLoan(gpa: std.mem.Allocator, place: nir.Place, access: AccessKind, live_loans: BitSet, origin_res: *const origin_mod.OriginResult, reserved: BitSet, ignore_pt: ?nir.StmtPoint, through: ?*const origin_mod.Ancestors, through_id: ?origin_mod.LoanId, through_disj: ?origin_mod.DisjointTag) !?nir.BorrowKind {
    if (place.root != .local) return null;
    var live_anc: origin_mod.Ancestors = .empty;
    defer live_anc.deinit(gpa);
    for (origin_res.local_loan_csr.slice(place.root.local.index())) |lid| {
        if (!live_loans.isSet(lid) or (through != null and through.?.contains(lid))) continue;
        const loan = origin_res.loans[lid];
        if (loan.kind != .concrete) continue;
        const c = loan.kind.concrete;
        if (ignore_pt == c.creation_point or !c.place.overlaps(place)) continue;
        if (through_disj) |td| if (loan.disjoint_tag) |ld| if (td.root_loan == ld.root_loan and (td.point != ld.point or td.comp != ld.comp)) {
            var is_parent = false;
            if (through_id) |tid| {
                try origin_mod.collectAncestors(gpa, origin_res.loans, lid, &live_anc);
                is_parent = live_anc.contains(tid);
            }
            if (!is_parent) continue;
        };
        const is_res = if (c.two_phase_local) |tpl| reserved.isSet(tpl.index()) else false;
        const is_read = access == .read or access == .shared_borrow;
        if (if (c.borrow_kind == .shared) !is_read else (!is_read or !is_res)) return c.borrow_kind;
    }
    return null;
}

fn checkReturnOrigin(gpa: std.mem.Allocator, f: *const nir.NirFn, ret_op: nir.Operand, origin_res: *const origin_mod.OriginResult, span: base.Span, diags: *DiagnosticBag) !void {
    if (!f.ret_is_view) return;
    if (ret_op.place()) |rp| if (rp.root == .local and rp.projs.len == 0) for (f.getLocal(rp.root.local).component_origins) |co| if (co != .none)
        try checkOriginVarReturnBounds(gpa, f, co, origin_res, span, diags);
    if (origin_mod.originOfOperand(f, origin_res.content_vars, null, ret_op)) |ro| try checkOriginVarReturnBounds(gpa, f, ro, origin_res, span, diags);
    // What the returned view reaches must outlive the frame too.
    if (ret_op.place()) |rp| if (rp.root == .local) {
        const c = origin_res.content_vars[rp.root.local.index()];
        if (c != .none) try checkContentEscape(gpa, c, origin_res, span, diags, "returned view reaches a local stack place that would dangle");
    };
}

fn checkParamContentEscape(gpa: std.mem.Allocator, f: *const nir.NirFn, origin_res: *const origin_mod.OriginResult, span: base.Span, diags: *DiagnosticBag) !void {
    for (0..f.param_count) |pi| if (origin_res.content_vars[pi] != .none)
        try checkContentEscape(gpa, origin_res.content_vars[pi], origin_res, span, diags, "view written through `&mut`/`&out` parameter originates from local stack place and would dangle");
}

fn checkContentEscape(gpa: std.mem.Allocator, c: nir.OriginVarId, origin_res: *const origin_mod.OriginResult, span: base.Span, diags: *DiagnosticBag, comptime msg: []const u8) !void {
    var it = origin_res.origin_mat.row(c.index()).iterator();
    while (it.next()) |lid| if (origin_res.loans[lid].slot == null and !outlivesFrame(origin_res.loans[lid]))
        return diags.addError(gpa, .dangling_return_view, span, msg, .{});
}

/// A loan on a `static` never dangles and needs no caller-visible origin: statics live forever and hold only Escape types.
fn outlivesFrame(loan: origin_mod.Loan) bool {
    return loan.kind == .concrete and loan.kind.concrete.place.root == .static_var;
}

fn checkOriginVarReturnBounds(gpa: std.mem.Allocator, f: *const nir.NirFn, ro: nir.OriginVarId, origin_res: *const origin_mod.OriginResult, span: base.Span, diags: *DiagnosticBag) !void {
    var it = origin_res.origin_mat.row(ro.index()).iterator();
    while (it.next()) |lid| {
        if (outlivesFrame(origin_res.loans[lid])) continue;
        const slot = origin_res.loans[lid].slot orelse return diags.addError(gpa, .dangling_return_view, span, "returned view originates from local stack place and would dangle", .{});
        // Rule 37: whoever calls a closure through a bound does not keep its environment borrowed.
        if (f.in_bound and f.env != .none and slot == .param_deref and slot.param_deref.param == 0) {
            const flds = slot.param_deref.fields;
            if (flds.len == 0 or flds[0] >= f.env_views.len or !f.env_views[flds[0]])
                return diags.addError(gpa, .closure_capture_error, span, "a closure passed as a callable bound, `dyn` or `fn` cannot return a borrow of what it captured by value (rule 37)", .{});
        }
        if (f.declared_bounds.has_from_clause) {
            for (f.declared_bounds.from_slots) |be| if (be.slot.contains(slot)) break else {} else return diags.addError(gpa, .origin_bound_violation, span, "returned view origin escapes declared `from` upper bound", .{});
        }
    }
}
