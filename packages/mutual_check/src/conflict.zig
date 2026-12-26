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

/// Conflict Checking (design doc p. 9-10).
/// Walks each block backward maintaining `Live(P) = Union_{v in live(P)} O[v]`,
/// checks prefix-overlapping accesses, return origin bounds (`from(...)`),
/// two-phase borrow reservations, and global `static mut` interference via callee `rd`/`wr`!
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
    const view_count = live_res.viewCount();
    const loan_count = origin_res.loans.len;

    var live_views = try BitSet.initEmpty(gpa, view_count);
    defer live_views.deinit(gpa);
    var live_loans = try BitSet.initEmpty(gpa, loan_count);
    defer live_loans.deinit(gpa);
    // Tracks two-phase borrow locals currently in their reservation window (before activate_two_phase)
    var reserved_two_phase = try BitSet.initEmpty(gpa, f.locals.len);
    defer reserved_two_phase.deinit(gpa);

    for (f.blocks, 0..) |blk, bi| {
        if (view_count > 0) live_views.copyFrom(live_res.live_out.row(bi));
        reserved_two_phase.clearAll();

        if (origin_mod.returnOrigin(f, blk.terminator)) |ro|
            try checkReturnOrigin(gpa, f, ro, origin_res, blk.terminator.span, diags);

        // Update live views for terminator uses
        switch (blk.terminator.kind) {
            .branch => |br| markOp(live_res.local_to_view, br.cond, &live_views),
            .switch_int => |sw| markOp(live_res.local_to_view, sw.discr, &live_views),
            .return_val => |rv| if (rv) |op| markOp(live_res.local_to_view, op, &live_views),
            .tail_call => |tc| for (tc.args) |a| markOp(live_res.local_to_view, a, &live_views),
            .goto, .abort => {},
        }

        // Walk statements backward
        var i = blk.stmts.len;
        while (i > 0) {
            i -= 1;
            const stmt = blk.stmts[i];

            // Compute Live(P) right AFTER statement (before stepping backward past stmt)
            // Note: for conflict checking at statement P, loans live *across* P (needed after P) conflict with P!
            computeLiveLoans(f, origin_res, live_res, live_views, &live_loans);

            switch (stmt.kind) {
                .activate_two_phase => |lid| {
                    // Activating the reserved `&mut` borrow right before the call:
                    // check exclusive borrow conflict against all currently live loans (excluding itself)!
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
                    // Going backward before activate_two_phase enters the reservation window!
                    reserved_two_phase.set(lid.index());
                },
                .assign => |a| {
                    // Check write to dest (if writing through deref/field/static or overwriting borrowed local)
                    if (a.dest.root == .static_var or a.dest.projs.len > 0 or a.dest.root == .local) {
                        // A fresh init of an unused temp has no live loans; checking all writes catches overwrites of borrowed vars!
                        try checkAccessAgainstLive(gpa, mod, f, a.dest, .write, live_loans, origin_res, reserved_two_phase, null, stmt.span, interner, diags);
                    }
                    // Check rvalue accesses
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
                            // If this was a two-phase reservation, we leave the reservation window now (going backward)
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
                    // Global `static mut` interference rule (design doc p. 10-11 & 13):
                    // - If `sid ∈ wr(f)` and ANY overlapping loan on `sid` is live -> ERROR!
                    // - If `sid ∈ rd(f)` and ANY overlapping EXCLUSIVE loan on `sid` is live -> ERROR!
                    if (c.callee == .direct) {
                        const callee_sum = &summaries[c.callee.direct.index()];
                        for (callee_sum.wr.items) |sid| {
                            try checkGlobalInterference(gpa, mod, sid, true, live_loans, origin_res, stmt, interner, diags);
                        }
                        for (callee_sum.rd.items) |sid| {
                            try checkGlobalInterference(gpa, mod, sid, false, live_loans, origin_res, stmt, interner, diags);
                        }
                    }
                },
                .drop => |dr| {
                    try checkAccessAgainstLive(gpa, mod, f, nir.Place.local(dr.local), .move_or_drop, live_loans, origin_res, reserved_two_phase, null, stmt.span, interner, diags);
                },
                .scope_end => |lid| {
                    // Rule 5 (p. 5 & 10): A loan pointing to a local place MUST NOT be live at its scope end!
                    // View parameters (`v: &Vec<T>`) borrow caller-owned memory, so reborrowing `&v[0]` outlives the param slot.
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

            // Step live_views backward past stmt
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
            // Moving a non-Copy owned value conflicts with any live loan on that place
            const ak: AccessKind = if (p.root == .local and f.getLocal(p.root.local).is_view) .read else .move_or_drop;
            try checkAccessAgainstLive(gpa, mod, f, p, ak, live_loans, origin_res, reserved_two_phase, null, span, interner, diags);
        },
    }
}

/// Core alias-xor-mutation conflict table (design doc p. 10).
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
    var conflict = conflictingLoan(place, access, live_loans, origin_res, reserved_two_phase, ignore_point, null);
    // A write through a local view must also be checked at the original borrowed place.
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
                conflict = conflictingLoan(target, access, live_loans, origin_res, reserved_two_phase, ignore_point, &ancestors);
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
    place: nir.Place,
    access: AccessKind,
    live_loans: BitSet,
    origin_res: *const origin_mod.OriginResult,
    reserved_two_phase: BitSet,
    ignore_point: ?nir.StmtPoint,
    through: ?*const origin_mod.Ancestors,
) ?nir.BorrowKind {
    const candidate_loans: []const origin_mod.LoanId = switch (place.root) {
        .local => |lid| origin_res.local_loan_csr.slice(lid.index()),
        .static_var => |sid| origin_res.static_loan_csr.slice(sid.index()),
    };

    for (candidate_loans) |loan_id| {
        if (through) |ancestors| if (ancestors.contains(loan_id)) continue;
        if (!live_loans.isSet(loan_id)) continue;

        const loan = origin_res.loans[loan_id];
        if (loan.kind != .concrete) continue;
        const c = loan.kind.concrete;
        if (ignore_point == c.creation_point) continue;
        if (!c.place.overlaps(place)) continue;

        // Two-phase borrow reservation rule (p. 10):
        // While reserved (not yet activated), reads & shared borrows are ALLOWED (so `v.push(v.len())` passes)!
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

fn checkGlobalInterference(
    gpa: std.mem.Allocator,
    mod: *const nir.NirModule,
    sid: types.StaticId,
    is_write: bool,
    live_loans: BitSet,
    origin_res: *const origin_mod.OriginResult,
    stmt: nir.Stmt,
    interner: *const Interner,
    diags: *DiagnosticBag,
) !void {
    const loans_for_static = origin_res.static_loan_csr.slice(sid.index());
    for (loans_for_static) |loan_id| {
        if (!live_loans.isSet(loan_id)) continue;
        const loan = origin_res.loans[loan_id];
        if (loan.kind != .concrete) continue;
        if (loan.kind.concrete.creation_point == stmt.point) continue;
        const is_excl = loan.kind.concrete.borrow_kind != .shared;
        if (is_write or is_excl) {
            const name = interner.resolve(mod.statics.items[sid.index()].name);
            const rw = if (is_write) "writes" else "reads";
            try diags.addError(
                gpa,
                .global_interference,
                stmt.span,
                "call {s} `static mut {s}` while a conflicting borrow is live",
                .{ rw, name },
            );
            return;
        }
    }
}

/// Return origin rule (design doc p. 3, 5, 10):
/// 1. Every loan in O[ret] must be a pseudo-loan or rooted at a parameter (NOT a local variable!).
/// 2. If `from(...)` bound is declared, every slot in O[ret] must lie within the declared upper bound!
fn checkReturnOrigin(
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
            for (f.declared_bounds.from_slots) |bound_slot| {
                if (bound_slot.contains(slot) or (slot == .content and (bound_slot.contains(.{ .param = slot.content }) or bound_slot.contains(types.OriginSlot.pointee(slot.content, &.{}))))) {
                    allowed = true;
                    break;
                }
            }
            if (!allowed) {
                try diags.addError(
                    gpa,
                    .origin_bound_violation,
                    span,
                    "returned view origin escapes declared `from(...)` upper bound",
                    .{},
                );
                return;
            }
        }
    }
}
