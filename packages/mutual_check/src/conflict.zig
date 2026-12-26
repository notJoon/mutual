const std = @import("std");
const base = @import("mutual_base");
const types = @import("mutual_types");
const nir = @import("mutual_nir");
const origin_mod = @import("origin.zig");
const liveness_mod = @import("liveness.zig");

const BitSet = base.BitSet;
const DiagnosticBag = base.DiagnosticBag;

pub const AccessKind = enum { read, shared_borrow, write, exclusive_borrow, move_or_drop, scope_end };

pub fn checkConflicts(gpa: std.mem.Allocator, mod: *const nir.NirModule, f: *const nir.NirFn, origin_res: *const origin_mod.OriginResult, live_res: *const liveness_mod.LivenessResult, summaries: []const types.FnSummary, interner: *const base.Interner, diags: *DiagnosticBag) !void {
    _ = summaries;
    const vc = live_res.viewCount();
    var live_views = try BitSet.initEmpty(gpa, vc);
    defer live_views.deinit(gpa);
    var live_loans = try BitSet.initEmpty(gpa, origin_res.loans.len);
    defer live_loans.deinit(gpa);
    var reserved = try BitSet.initEmpty(gpa, f.locals.len);
    defer reserved.deinit(gpa);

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
        fn go(c: @This(), op: nir.Operand) !void {
            const p = op.place() orelse return;
            const ak: AccessKind = if (op == .move and !(p.root == .local and c.f.getLocal(p.root.local).is_view)) .move_or_drop else .read;
            try checkAccess(c.gpa, c.mod, c.f, p, ak, c.live_loans, c.origin_res, c.reserved, null, c.span, c.interner, c.diags);
        }
    };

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
            },
            .branch => |br| liveness_mod.markOp(live_res.local_to_view, br.cond, &live_views),
            .switch_int => |sw| liveness_mod.markOp(live_res.local_to_view, sw.discr, &live_views),
            .goto, .abort => {},
        }

        var i = blk.stmts.len;
        while (i > 0) {
            i -= 1;
            const stmt = blk.stmts[i];
            computeLiveLoans(f, origin_res, live_res, live_views, &live_loans);
            const ctx = OpCtx{ .gpa = gpa, .mod = mod, .f = f, .live_loans = live_loans, .origin_res = origin_res, .reserved = reserved, .span = stmt.span, .interner = interner, .diags = diags };
            switch (stmt.kind) {
                .activate_two_phase => |lid| {
                    for (origin_res.loans) |loan| if (loan.kind == .concrete and loan.kind.concrete.two_phase_local == lid)
                        try checkAccess(gpa, mod, f, loan.kind.concrete.place, .exclusive_borrow, live_loans, origin_res, reserved, loan.kind.concrete.creation_point, stmt.span, interner, diags);
                    reserved.set(lid.index());
                },
                .assign => |a| {
                    if (a.dest.root == .local) try checkAccess(gpa, mod, f, a.dest, .write, live_loans, origin_res, reserved, null, stmt.span, interner, diags);
                    try a.rvalue.forOperands(ctx, OpCtx.go);
                    switch (a.rvalue) {
                        .borrow => |br| if (br.two_phase and a.dest.root == .local) reserved.unset(a.dest.root.local.index()) else try checkAccess(gpa, mod, f, br.place, if (br.kind == .shared) .shared_borrow else .exclusive_borrow, live_loans, origin_res, reserved, stmt.point, stmt.span, interner, diags),
                        .reborrow => |rb| try checkAccess(gpa, mod, f, rb.place, if (rb.kind == .shared) .shared_borrow else .exclusive_borrow, live_loans, origin_res, reserved, stmt.point, stmt.span, interner, diags),
                        .mmio_read, .len_of => |p| try checkAccess(gpa, mod, f, p, .read, live_loans, origin_res, reserved, null, stmt.span, interner, diags),
                        else => {},
                    }
                },
                .call => |c| for (c.args) |op| try OpCtx.go(ctx, op),
                .drop => |dr| try checkAccess(gpa, mod, f, nir.Place.local(dr.local), .move_or_drop, live_loans, origin_res, reserved, null, stmt.span, interner, diags),
                .scope_end => |lid| if (!(f.getLocal(lid).is_param and f.getLocal(lid).is_view))
                    try checkAccess(gpa, mod, f, nir.Place.local(lid), .scope_end, live_loans, origin_res, reserved, null, stmt.span, interner, diags),
                .box_unbox => |bu| try checkAccess(gpa, mod, f, nir.Place.local(bu.src), .move_or_drop, live_loans, origin_res, reserved, null, stmt.span, interner, diags),
                .nop => {},
            }
            if (vc > 0) liveness_mod.stepStmtBackward(f, stmt, live_res.local_to_view, &live_views);
        }
    }
}

fn computeLiveLoans(f: *const nir.NirFn, origin_res: *const origin_mod.OriginResult, live_res: *const liveness_mod.LivenessResult, live_views: BitSet, out: *BitSet) void {
    out.clearAll();
    if (origin_res.loans.len == 0) return;
    var it = live_views.iterator();
    while (it.next()) |vi| {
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

fn conflictingLoan(gpa: std.mem.Allocator, place: nir.Place, access: AccessKind, live_loans: BitSet, origin_res: *const origin_mod.OriginResult, reserved: BitSet, ignore_pt: ?nir.StmtPoint, through: ?*const origin_mod.Ancestors, through_id: ?origin_mod.LoanId, through_disj: ?origin_mod.DisjointTag) !?nir.BorrowKind {
    if (place.root != .local) return null;
    var live_anc: origin_mod.Ancestors = .empty;
    defer live_anc.deinit(gpa);
    for (origin_res.local_loan_csr.slice(place.root.local.index())) |lid| {
        if ((through != null and through.?.contains(lid)) or !live_loans.isSet(lid)) continue;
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
        if (f.declared_bounds.has_from_clause) {
            for (f.declared_bounds.from_slots) |be| if (be.slot.contains(slot)) break else {} else return diags.addError(gpa, .origin_bound_violation, span, "returned view origin escapes declared `from` upper bound", .{});
        }
    }
}
