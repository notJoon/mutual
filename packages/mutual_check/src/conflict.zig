const std = @import("std");
const base = @import("mutual_base");
const types = @import("mutual_types");
const nir = @import("mutual_nir");
const origin_mod = @import("origin.zig");
const liveness_mod = @import("liveness.zig");

const BitSet = base.BitSet;
const DiagnosticBag = base.DiagnosticBag;
const Interner = base.Interner;
const FnSummary = types.FnSummary;

pub const AccessKind = enum {
    read,
    shared_borrow,
    write,
    exclusive_borrow,
    move_or_drop,
    scope_end,
};

/// Conflict Checking:
/// Walks each block backward maintaining `Live(P) = Union_{v in live(P)} O[v]`,
/// checks prefix-overlapping accesses (respecting disjoint split tags),
/// return origin bounds (`from`), and two-phase borrow reservations.
pub fn checkConflicts(
    gpa: std.mem.Allocator,
    mod: *const nir.NirModule,
    f: *const nir.NirFn,
    origin_res: *const origin_mod.OriginResult,
    live_res: *const liveness_mod.LivenessResult,
    summaries: []const FnSummary,
    interner: *const Interner,
    diags: *DiagnosticBag,
) !void {
    _ = summaries;
    const view_count = live_res.viewCount();
    const loan_count = origin_res.loans.len;

    var live_views = try BitSet.initEmpty(gpa, view_count);
    defer live_views.deinit(gpa);
    var live_loans = try BitSet.initEmpty(gpa, loan_count);
    defer live_loans.deinit(gpa);
    var reserved_two_phase = try BitSet.initEmpty(gpa, f.locals.len);
    defer reserved_two_phase.deinit(gpa);

    for (f.blocks, 0..) |blk, bi| {
        if (view_count > 0) live_views.copyFrom(live_res.live_out.row(bi));
        reserved_two_phase.clearAll();

        switch (blk.terminator.kind) {
            .return_val => |rv| {
                if (rv) |op| {
                    try checkReturnOrigin(gpa, f, op, origin_res, blk.terminator.span, diags);
                }
                try checkParamContentEscape(gpa, f, origin_res, blk.terminator.span, diags);
            },
            .tail_call => {
                if (origin_mod.returnOrigin(f, blk.terminator)) |ro| {
                    try checkOriginVarReturnBounds(gpa, f, ro, origin_res, blk.terminator.span, diags);
                }
                try checkParamContentEscape(gpa, f, origin_res, blk.terminator.span, diags);
            },
            else => {},
        }

        switch (blk.terminator.kind) {
            .branch => |br| markOp(live_res.local_to_view, br.cond, &live_views),
            .switch_int => |sw| markOp(live_res.local_to_view, sw.discr, &live_views),
            .return_val => |rv| if (rv) |op| markOp(live_res.local_to_view, op, &live_views),
            .tail_call => |tc| for (tc.args) |a| markOp(live_res.local_to_view, a, &live_views),
            .goto, .abort => {},
        }

        var i = blk.stmts.len;
        while (i > 0) {
            i -= 1;
            const stmt = blk.stmts[i];

            computeLiveLoans(f, origin_res, live_res, live_views, &live_loans);

            switch (stmt.kind) {
                .activate_two_phase => |lid| {
                    for (origin_res.loans) |loan| {
                        if (loan.kind == .concrete and loan.kind.concrete.two_phase_local == lid) {
                            try checkAccessAgainstLive(
                                gpa,
                                mod,
                                f,
                                loan.kind.concrete.place,
                                .exclusive_borrow,
                                live_loans,
                                origin_res,
                                reserved_two_phase,
                                loan.kind.concrete.creation_point,
                                stmt.span,
                                interner,
                                diags,
                            );
                        }
                    }
                    reserved_two_phase.set(lid.index());
                },
                .assign => |a| {
                    if (a.dest.root == .local) {
                        try checkAccessAgainstLive(gpa, mod, f, a.dest, .write, live_loans, origin_res, reserved_two_phase, null, stmt.span, interner, diags);
                    }
                    switch (a.rvalue) {
                        .use => |op| try checkOperandAccess(gpa, mod, f, op, live_loans, origin_res, reserved_two_phase, stmt.span, interner, diags),
                        .binary => |b| {
                            try checkOperandAccess(gpa, mod, f, b.lhs, live_loans, origin_res, reserved_two_phase, stmt.span, interner, diags);
                            try checkOperandAccess(gpa, mod, f, b.rhs, live_loans, origin_res, reserved_two_phase, stmt.span, interner, diags);
                        },
                        .unary => |u| try checkOperandAccess(gpa, mod, f, u.operand, live_loans, origin_res, reserved_two_phase, stmt.span, interner, diags),
                        .aggregate => |ag| for (ag.fields) |op| try checkOperandAccess(gpa, mod, f, op, live_loans, origin_res, reserved_two_phase, stmt.span, interner, diags),
                        .box_new => |bn| try checkOperandAccess(gpa, mod, f, bn.inner, live_loans, origin_res, reserved_two_phase, stmt.span, interner, diags),
                        .borrow => |br| {
                            if (br.two_phase and a.dest.root == .local) {
                                reserved_two_phase.unset(a.dest.root.local.index());
                            } else {
                                const ak: AccessKind = if (br.kind == .shared) .shared_borrow else .exclusive_borrow;
                                try checkAccessAgainstLive(gpa, mod, f, br.place, ak, live_loans, origin_res, reserved_two_phase, stmt.point, stmt.span, interner, diags);
                            }
                        },
                        .reborrow => |rb| {
                            const ak: AccessKind = if (rb.kind == .shared) .shared_borrow else .exclusive_borrow;
                            try checkAccessAgainstLive(gpa, mod, f, rb.place, ak, live_loans, origin_res, reserved_two_phase, stmt.point, stmt.span, interner, diags);
                        },
                        .mmio_read, .len_of => |p| {
                            try checkAccessAgainstLive(gpa, mod, f, p, .read, live_loans, origin_res, reserved_two_phase, null, stmt.span, interner, diags);
                        },
                    }
                },
                .call => |c| {
                    for (c.args) |op| {
                        try checkOperandAccess(gpa, mod, f, op, live_loans, origin_res, reserved_two_phase, stmt.span, interner, diags);
                    }
                },
                .drop => |dr| {
                    try checkAccessAgainstLive(gpa, mod, f, nir.Place.local(dr.local), .move_or_drop, live_loans, origin_res, reserved_two_phase, null, stmt.span, interner, diags);
                },
                .scope_end => |lid| {
                    const l = f.getLocal(lid);
                    if (!(l.is_param and l.is_view)) {
                        try checkAccessAgainstLive(gpa, mod, f, nir.Place.local(lid), .scope_end, live_loans, origin_res, reserved_two_phase, null, stmt.span, interner, diags);
                    }
                },
                .box_unbox => |bu| {
                    try checkAccessAgainstLive(gpa, mod, f, nir.Place.local(bu.src), .move_or_drop, live_loans, origin_res, reserved_two_phase, null, stmt.span, interner, diags);
                },
                .nop => {},
            }

            if (view_count > 0) {
                liveness_mod.stepStmtBackward(f, stmt, live_res.local_to_view, &live_views);
            }
        }
    }
}

fn markOp(local_to_view: []const ?u32, op: nir.Operand, live: *BitSet) void {
    switch (op) {
        .constant => {},
        .copy, .move => |p| {
            if (p.root == .local) {
                if (local_to_view[p.root.local.index()]) |vi| live.set(vi);
            }
        },
    }
}

fn computeLiveLoans(
    f: *const nir.NirFn,
    origin_res: *const origin_mod.OriginResult,
    live_res: *const liveness_mod.LivenessResult,
    live_views: BitSet,
    out: *BitSet,
) void {
    out.clearAll();
    if (origin_res.loans.len == 0) return;
    var it = live_views.iterator();
    while (it.next()) |vi| {
        const lid = live_res.view_to_local[vi];
        const l = f.getLocal(lid);
        if (l.origin_var != .none) {
            _ = out.unionWith(origin_res.origin_mat.row(l.origin_var.index()));
        }
        for (l.component_origins) |co| {
            if (co != .none) {
                _ = out.unionWith(origin_res.origin_mat.row(co.index()));
            }
        }
    }
}

fn checkOperandAccess(
    gpa: std.mem.Allocator,
    mod: *const nir.NirModule,
    f: *const nir.NirFn,
    op: nir.Operand,
    live_loans: BitSet,
    origin_res: *const origin_mod.OriginResult,
    reserved_two_phase: BitSet,
    span: base.Span,
    interner: *const Interner,
    diags: *DiagnosticBag,
) !void {
    switch (op) {
        .constant => {},
        .copy => |p| try checkAccessAgainstLive(gpa, mod, f, p, .read, live_loans, origin_res, reserved_two_phase, null, span, interner, diags),
        .move => |p| {
            const ak: AccessKind = if (p.root == .local and f.getLocal(p.root.local).is_view) .read else .move_or_drop;
            try checkAccessAgainstLive(gpa, mod, f, p, ak, live_loans, origin_res, reserved_two_phase, null, span, interner, diags);
        },
    }
}

fn checkAccessAgainstLive(
    gpa: std.mem.Allocator,
    mod: *const nir.NirModule,
    f: *const nir.NirFn,
    place: nir.Place,
    access: AccessKind,
    live_loans: BitSet,
    origin_res: *const origin_mod.OriginResult,
    reserved_two_phase: BitSet,
    ignore_point: ?nir.StmtPoint,
    span: base.Span,
    interner: *const Interner,
    diags: *DiagnosticBag,
) !void {
    var conflict = try conflictingLoan(gpa, place, access, live_loans, origin_res, reserved_two_phase, ignore_point, null, null, null);
    // An access through a local view must also be checked at the original borrowed place.
    if (conflict == null and place.root == .local and place.projs.len > 0 and place.projs[0] == .deref) {
        const src = f.getLocal(place.root.local).origin_var;
        if (src != .none) {
            var ancestors: origin_mod.Ancestors = .empty;
            defer ancestors.deinit(gpa);
            var it = origin_res.origin_mat.row(src.index()).iterator();
            while (it.next()) |id| {
                const loan = origin_res.loans[id];
                if (loan.kind != .concrete) continue;
                const target = try origin_mod.projectPlace(gpa, loan, place.projs[1..]);
                defer if (place.projs.len > 1) gpa.free(target.projs);
                try origin_mod.collectAncestors(gpa, origin_res.loans, loan.id, &ancestors);
                conflict = try conflictingLoan(gpa, target, access, live_loans, origin_res, reserved_two_phase, ignore_point, &ancestors, loan.id, loan.disjoint_tag);
                if (conflict != null) break;
            }
        }
    }
    if (conflict) |kind| {
        const name: []const u8 = switch (place.root) {
            .local => |lid| interner.resolve(f.getLocal(lid).name),
            .static_var => |sid| interner.resolve(mod.statics.items[sid.index()].name),
        };
        const loan_desc: []const u8 = if (kind == .shared) "shared" else "exclusive";
        try diags.addError(
            gpa,
            .borrow_conflict,
            span,
            "cannot perform `{s}` on `{s}` while a live {s} borrow overlaps it",
            .{ @tagName(access), name, loan_desc },
        );
    }
}

fn conflictingLoan(
    gpa: std.mem.Allocator,
    place: nir.Place,
    access: AccessKind,
    live_loans: BitSet,
    origin_res: *const origin_mod.OriginResult,
    reserved_two_phase: BitSet,
    ignore_point: ?nir.StmtPoint,
    through: ?*const origin_mod.Ancestors,
    through_loan_id: ?origin_mod.LoanId,
    through_disjoint: ?origin_mod.DisjointTag,
) !?nir.BorrowKind {
    const candidate_loans: []const origin_mod.LoanId = switch (place.root) {
        .local => |lid| origin_res.local_loan_csr.slice(lid.index()),
        .static_var => return null,
    };

    var live_ancestors: origin_mod.Ancestors = .empty;
    defer live_ancestors.deinit(gpa);

    for (candidate_loans) |loan_id| {
        if (through) |ancestors| if (ancestors.contains(loan_id)) continue;
        if (!live_loans.isSet(loan_id)) continue;

        const loan = origin_res.loans[loan_id];
        if (loan.kind != .concrete) continue;
        const c = loan.kind.concrete;
        if (ignore_point == c.creation_point) continue;
        if (!c.place.overlaps(place)) continue;

        // Disjoint split loans (`split_at_mut`, `IterMut::next`, including nested splits!) from the
        // same root with distinct `(point, comp)` tags do not conflict with each other, PROVIDED
        // neither loan is an ancestor of the other (so mutating parent `a` while sub-slice `a1`
        // is live STILL conflicts, and mutating root `s` directly STILL conflicts!).
        if (through_disjoint) |td| {
            if (loan.disjoint_tag) |ld| {
                if (td.root_loan == ld.root_loan and (td.point != ld.point or td.comp != ld.comp)) {
                    var is_parent = false;
                    if (through_loan_id) |tlid| {
                        try origin_mod.collectAncestors(gpa, origin_res.loans, loan_id, &live_ancestors);
                        is_parent = live_ancestors.contains(tlid);
                    }
                    if (!is_parent) continue;
                }
            }
        }

        const is_reserved_only = if (c.two_phase_local) |tpl| reserved_two_phase.isSet(tpl.index()) else false;

        const conflict = switch (c.borrow_kind) {
            .shared => switch (access) {
                .read, .shared_borrow => false,
                .write, .exclusive_borrow, .move_or_drop, .scope_end => true,
            },
            .exclusive, .out => switch (access) {
                .read, .shared_borrow => !is_reserved_only,
                .write, .exclusive_borrow, .move_or_drop, .scope_end => true,
            },
        };

        if (conflict) return c.borrow_kind;
    }
    return null;
}

/// Return origin rule:
/// 1. Every loan in O[ret] must be a pseudo-loan or rooted at a parameter (NOT a local variable!).
/// 2. If `from` bound is declared, every slot in O[ret] must lie within the declared upper bound!
fn checkReturnOrigin(
    gpa: std.mem.Allocator,
    f: *const nir.NirFn,
    ret_op: nir.Operand,
    origin_res: *const origin_mod.OriginResult,
    span: base.Span,
    diags: *DiagnosticBag,
) !void {
    if (!f.ret_is_view) return;
    // Check per-component origins for tuple returns as well as the whole return origin!
    const ret_place: ?nir.Place = switch (ret_op) {
        .copy => |p| p,
        .move => |p| p,
        .constant => null,
    };
    if (ret_place) |rp| {
        if (rp.root == .local and rp.projs.len == 0) {
            const rl = f.getLocal(rp.root.local);
            if (rl.component_origins.len > 0) {
                for (rl.component_origins) |co| {
                    if (co != .none) {
                        try checkOriginVarReturnBounds(gpa, f, co, origin_res, span, diags);
                    }
                }
            }
        }
    }
    const ro = origin_mod.originOfOperand(f, null, ret_op) orelse return;
    try checkOriginVarReturnBounds(gpa, f, ro, origin_res, span, diags);
}

fn checkParamContentEscape(
    gpa: std.mem.Allocator,
    f: *const nir.NirFn,
    origin_res: *const origin_mod.OriginResult,
    span: base.Span,
    diags: *DiagnosticBag,
) !void {
    for (f.locals) |l| {
        if (!l.is_param or l.content_origin_var == .none) continue;
        var it = origin_res.origin_mat.row(l.content_origin_var.index()).iterator();
        while (it.next()) |lid| {
            if (origin_res.loans[lid].slot == null) {
                try diags.addError(
                    gpa,
                    .dangling_return_view,
                    span,
                    "view written through `&mut`/`&out` parameter originates from local stack place and would dangle",
                    .{},
                );
                return;
            }
        }
    }
}

fn checkOriginVarReturnBounds(
    gpa: std.mem.Allocator,
    f: *const nir.NirFn,
    ro: nir.OriginVarId,
    origin_res: *const origin_mod.OriginResult,
    span: base.Span,
    diags: *DiagnosticBag,
) !void {
    var it = origin_res.origin_mat.row(ro.index()).iterator();
    while (it.next()) |lid| {
        const loan = origin_res.loans[lid];
        const slot_opt = loan.slot;
        if (slot_opt == null) {
            try diags.addError(
                gpa,
                .dangling_return_view,
                span,
                "returned view originates from local stack place and would dangle",
                .{},
            );
            return;
        }
        const slot = slot_opt.?;
        if (f.declared_bounds.has_from_clause) {
            var allowed = false;
            for (f.declared_bounds.from_slots) |bound_entry| {
                if (bound_entry.slot.contains(slot)) {
                    allowed = true;
                    break;
                }
            }
            if (!allowed) {
                try diags.addError(
                    gpa,
                    .origin_bound_violation,
                    span,
                    "returned view origin escapes declared `from` upper bound",
                    .{},
                );
                return;
            }
        }
    }
}
