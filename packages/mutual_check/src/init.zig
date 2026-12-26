const std = @import("std");
const base = @import("mutual_base");
const types = @import("mutual_types");
const nir = @import("mutual_nir");

const BitSet = base.BitSet;
const DenseBitMatrix = base.DenseBitMatrix;
const DiagnosticBag = base.DiagnosticBag;
const Interner = base.Interner;
const FnSummary = types.FnSummary;
const StaticId = types.StaticId;

pub const DropStrategy = enum(u8) {
    noop, // !may_init
    static_drop, // must_init
    drop_flag, // may_init && !must_init
};

pub const DropDecision = struct {
    point: nir.StmtPoint,
    local: nir.NirLocalId,
    strategy: DropStrategy,
};

pub const CallInit = struct {
    callee: ?types.FnId,
    initialized: BitSet,
    pub fn deinit(self: *CallInit, gpa: std.mem.Allocator) void {
        self.initialized.deinit(gpa);
    }
};

fn collectMove(gpa: std.mem.Allocator, paths: *std.ArrayList(nir.Place), op: nir.Operand) !void {
    if (op != .move or op.move.projs.len == 0) return;
    for (paths.items) |p| if (p.eql(op.move)) return;
    try paths.append(gpa, op.move);
}

fn projectedMoves(gpa: std.mem.Allocator, f: *const nir.NirFn) !std.ArrayList(nir.Place) {
    var paths: std.ArrayList(nir.Place) = .empty;
    errdefer paths.deinit(gpa);
    try paths.appendSlice(gpa, f.field_paths);
    for (f.blocks) |bb| {
        for (bb.stmts) |stmt| switch (stmt.kind) {
            .assign => |a| switch (a.rvalue) {
                .use => |op| try collectMove(gpa, &paths, op),
                .aggregate => |ag| for (ag.fields) |op| try collectMove(gpa, &paths, op),
                .box_new => |bn| try collectMove(gpa, &paths, bn.inner),
                .binary => |b| {
                    try collectMove(gpa, &paths, b.lhs);
                    try collectMove(gpa, &paths, b.rhs);
                },
                .unary => |u| try collectMove(gpa, &paths, u.operand),
                else => {},
            },
            .call => |c| for (c.args) |op| try collectMove(gpa, &paths, op),
            else => {},
        };
    }
    // Interior nodes are represented by their leaves.
    var i: usize = 0;
    while (i < paths.items.len) {
        const parent = paths.items[i];
        for (paths.items) |child| {
            if (child.projs.len > parent.projs.len and child.overlaps(parent)) {
                _ = paths.swapRemove(i);
                break;
            }
        } else {
            i += 1;
        }
    }
    return paths;
}

pub const InitResult = struct {
    /// Block x MovePath must-init matrix at block entry
    must_in: DenseBitMatrix,
    /// Block x MovePath may-init matrix at block entry
    may_in: DenseBitMatrix,
    /// Computed must-init summary at normal returns (init_is_top = true if no normal return exists)
    ret_init_is_top: bool,
    ret_must_init: BitSet,
    requires_init: BitSet,
    /// Drop elaboration decisions for every affine drop statement
    drop_decisions: std.ArrayList(DropDecision) = .empty,
    /// Move path counts: [0..local_count) = locals, [local_count..local_count+static_count) = statics
    local_count: usize,
    static_count: usize,
    /// Whether `irq_enable` was called and which late statics were must-init at each call
    call_inits: std.ArrayList(CallInit) = .empty,

    pub fn deinit(self: *InitResult, gpa: std.mem.Allocator) void {
        self.must_in.deinit(gpa);
        self.may_in.deinit(gpa);
        self.ret_must_init.deinit(gpa);
        self.requires_init.deinit(gpa);
        self.drop_decisions.deinit(gpa);
        for (self.call_inits.items) |*bs| bs.deinit(gpa);
        self.call_inits.deinit(gpa);
    }

    pub fn staticPathIdx(self: *const InitResult, sid: StaticId) usize {
        return self.local_count + sid.index();
    }
};

/// Forward Initialization Analysis (`must-init` and `may-init`, design doc p. 8-9).
/// Runs both in downward `must` fixpoint (emit_diags = false) and final check pass (emit_diags = true).
pub fn analyzeInit(
    gpa: std.mem.Allocator,
    mod: *const nir.NirModule,
    f: *const nir.NirFn,
    summaries: []const FnSummary,
    interner: *const Interner,
    diags: ?*DiagnosticBag,
) !InitResult {
    const local_count = f.locals.len;
    const static_count = mod.statics.items.len;
    var moves = try projectedMoves(gpa, f);
    defer moves.deinit(gpa);
    const paths = moves.items;
    const path_count = local_count + static_count + paths.len;
    const block_count = f.blocks.len;

    var must_in = try DenseBitMatrix.initFull(gpa, block_count, path_count);
    errdefer must_in.deinit(gpa);
    var may_in = try DenseBitMatrix.initEmpty(gpa, block_count, path_count);
    errdefer may_in.deinit(gpa);
    var must_out = try DenseBitMatrix.initFull(gpa, block_count, path_count);
    defer must_out.deinit(gpa);
    var may_out = try DenseBitMatrix.initEmpty(gpa, block_count, path_count);
    defer may_out.deinit(gpa);

    var ret_must_init = try BitSet.initFull(gpa, path_count);
    errdefer ret_must_init.deinit(gpa);
    var requires_init = try BitSet.initEmpty(gpa, static_count);
    errdefer requires_init.deinit(gpa);
    var has_normal_return = false;

    if (block_count == 0) {
        return .{
            .must_in = must_in,
            .may_in = may_in,
            .ret_init_is_top = true,
            .ret_must_init = ret_must_init,
            .requires_init = requires_init,
            .local_count = local_count,
            .static_count = static_count,
        };
    }

    // Entry block initial state:
    // - Parameters are initialized EXCEPT `&out` parameters (which start uninitialized!)
    // - Non-late statics are initialized; `late static` starts uninitialized
    var entry_must = must_in.rowMut(0);
    entry_must.clearAll();
    var entry_may = may_in.rowMut(0);
    entry_may.clearAll();
    for (f.locals, 0..) |l, i| {
        if (l.is_param and l.pass_mode != .out_view) {
            entry_must.set(i);
            entry_may.set(i);
        }
    }
    for (mod.statics.items, 0..) |st, si| {
        // Non-late statics are always initialized.
        // Inside #[interrupt] handlers, `late static`s are initialized prior to `irq_enable()`
        // and verified globally at link time in Stage 9 (`mutual_link`, design doc p. 13)!
        if (!st.is_late or f.is_interrupt) {
            entry_must.set(local_count + si);
            entry_may.set(local_count + si);
        }
    }

    // Only the diagnostic pass may assume preconditions checked by direct callers.
    const requirements = summaries[f.id.index()].requires_init.items;
    if (diags != null and requirements.len != 0 and !mod.fn_values.contains(f.id) and
        std.mem.indexOfScalar(u32, mod.call_graph_csr.targets, @backingInt(f.id)) != null)
    {
        for (mod.context_roots.items) |root| {
            if (root.fn_id == f.id) break;
        } else for (requirements) |sid| {
            entry_must.set(local_count + sid.index());
            entry_may.set(local_count + sid.index());
        }
    }

    for (paths, 0..) |p, i| if (entry_must.isSet(pathIndexOfPlace(p, local_count))) {
        entry_must.set(local_count + static_count + i);
        entry_may.set(local_count + static_count + i);
    };

    var cur_must = try BitSet.initEmpty(gpa, path_count);
    defer cur_must.deinit(gpa);
    var cur_may = try BitSet.initEmpty(gpa, path_count);
    defer cur_may.deinit(gpa);
    var old_must = try BitSet.initEmpty(gpa, path_count);
    defer old_must.deinit(gpa);
    var old_may = try BitSet.initEmpty(gpa, path_count);
    defer old_may.deinit(gpa);

    // Forward RPO fixpoint
    var changed = true;
    while (changed) {
        changed = false;
        for (0..block_count) |bi| {
            if (bi > 0) {
                const preds = f.pred_csr.slice(bi);
                if (preds.len > 0) {
                    var mi = must_in.rowMut(bi);
                    mi.setAll();
                    var yi = may_in.rowMut(bi);
                    yi.clearAll();
                    for (preds) |p| {
                        _ = mi.intersectWith(must_out.row(p));
                        _ = yi.unionWith(may_out.row(p));
                    }
                }
            }
            cur_must.copyFrom(must_in.row(bi));
            cur_may.copyFrom(may_in.row(bi));

            try transferBlock(gpa, paths, mod, f, bi, summaries, &cur_must, &cur_may, local_count, null, null, null, null, null);

            old_must.copyFrom(must_out.row(bi));
            old_may.copyFrom(may_out.row(bi));
            if (!old_must.eql(cur_must) or !old_may.eql(cur_may)) {
                var mo = must_out.rowMut(bi);
                mo.copyFrom(cur_must);
                var yo = may_out.rowMut(bi);
                yo.copyFrom(cur_may);
                changed = true;
            }
        }
    }

    // Final pass: collect drop decisions, return must-init summary, and emit diagnostics (if diags != null)
    var drop_decisions: std.ArrayList(DropDecision) = .empty;
    errdefer drop_decisions.deinit(gpa);
    var call_inits: std.ArrayList(CallInit) = .empty;
    errdefer {
        for (call_inits.items) |*bs| bs.deinit(gpa);
        call_inits.deinit(gpa);
    }

    for (0..block_count) |bi| {
        cur_must.copyFrom(must_in.row(bi));
        cur_may.copyFrom(may_in.row(bi));

        try transferBlock(
            gpa,
            paths,
            mod,
            f,
            bi,
            summaries,
            &cur_must,
            &cur_may,
            local_count,
            interner,
            diags,
            &requires_init,
            &drop_decisions,
            &call_inits,
        );

        const term = f.blocks[bi].terminator;
        switch (term.kind) {
            .branch => |br| try checkOperandInit(gpa, paths, mod, f, br.cond, cur_must, local_count, term.span, interner, diags, &requires_init),
            .switch_int => |sw| try checkOperandInit(gpa, paths, mod, f, sw.discr, cur_must, local_count, term.span, interner, diags, &requires_init),
            .tail_call => |tc| {
                if (tc.callee == .direct) {
                    try checkRequirements(gpa, mod, &summaries[tc.callee.direct.index()], cur_must, local_count, term.span, interner, diags, &requires_init);
                    try call_inits.ensureUnusedCapacity(gpa, 1);
                    call_inits.appendAssumeCapacity(.{ .callee = tc.callee.direct, .initialized = try cur_must.clone(gpa) });
                }
            },
            .return_val => |rv| {
                if (rv) |op| {
                    try checkOperandInit(gpa, paths, mod, f, op, cur_must, local_count, term.span, interner, diags, &requires_init);
                }
                has_normal_return = true;
                _ = ret_must_init.intersectWith(cur_must);

                // On normal return: &out params and &mut targets must be must-init (p. 9)!
                if (diags) |db| {
                    for (f.locals, 0..) |l, li| {
                        if (!l.is_param) continue;
                        if (l.pass_mode == .out_view and !cur_must.isSet(li)) {
                            try db.addError(gpa, .out_param_uninit, term.span, "`&out` parameter `{s}` is not initialized on all return paths", .{interner.resolve(l.name)});
                        } else if (l.pass_mode == .mut_view and !cur_must.isSet(li)) {
                            try db.addError(gpa, .mut_ref_uninit_on_return, term.span, "`&mut` parameter `{s}` target left uninitialized on return", .{interner.resolve(l.name)});
                        }
                    }
                }
            },
            else => {},
        }
    }

    return .{
        .must_in = must_in,
        .may_in = may_in,
        .ret_init_is_top = !has_normal_return,
        .ret_must_init = ret_must_init,
        .requires_init = requires_init,
        .drop_decisions = drop_decisions,
        .local_count = local_count,
        .static_count = static_count,
        .call_inits = call_inits,
    };
}

fn pathIndexOfPlace(p: nir.Place, local_count: usize) usize {
    return switch (p.root) {
        .local => |lid| lid.index(),
        .static_var => |sid| local_count + sid.index(),
    };
}

fn checkOperandInit(
    gpa: std.mem.Allocator,
    paths: []const nir.Place,
    mod: *const nir.NirModule,
    f: *const nir.NirFn,
    op: nir.Operand,
    cur_must: BitSet,
    local_count: usize,
    span: base.Span,
    interner: ?*const Interner,
    diags: ?*DiagnosticBag,
    requires_init: ?*BitSet,
) !void {
    const place: nir.Place = switch (op) {
        .constant => return,
        .copy => |p| p,
        .move => |p| p,
    };
    const pidx = pathIndexOfPlace(place, local_count);
    var initialized = cur_must.isSet(pidx);
    var matched = false;
    for (paths, 0..) |p, i| if (place.overlaps(p)) {
        if (!matched) initialized = true;
        matched = true;
        initialized = initialized and cur_must.isSet(local_count + mod.statics.items.len + i);
    };
    if (!initialized) {
        if (place.root == .static_var and mod.statics.items[place.root.static_var.index()].is_late) {
            if (requires_init) |set| set.set(place.root.static_var.index());
        }
        if (diags) |db| {
            const intr = interner.?;
            switch (place.root) {
                .local => |lid| {
                    const l = f.getLocal(lid);
                    // Only report on user-named variables (or params), skip internal unit temps
                    if (l.name != .empty) {
                        try db.addError(gpa, .use_of_moved_value, span, "use of moved or uninitialized value `{s}`", .{intr.resolve(l.name)});
                    }
                },
                .static_var => |sid| {
                    const st = mod.statics.items[sid.index()];
                    try db.addError(gpa, .late_static_uninit, span, "read of `late static` `{s}` before it is must-initialized", .{intr.resolve(st.name)});
                },
            }
        }
    }
}

fn updatePlace(paths: []const nir.Place, offset: usize, local_count: usize, p: nir.Place, must: *BitSet, may: *BitSet, initialized: bool) void {
    const root = pathIndexOfPlace(p, local_count);
    var any = false;
    var all_must = true;
    var any_may = false;
    for (paths, 0..) |leaf, i| {
        if (!p.root.eql(leaf.root)) continue;
        any = true;
        if (p.overlaps(leaf) and p.projs.len <= leaf.projs.len) {
            if (initialized) {
                must.set(offset + i);
                may.set(offset + i);
            } else {
                must.unset(offset + i);
                may.unset(offset + i);
            }
        }
        all_must = all_must and must.isSet(offset + i);
        any_may = any_may or may.isSet(offset + i);
    }
    if (if (any) all_must else initialized) must.set(root) else must.unset(root);
    if (if (any) any_may else initialized) may.set(root) else may.unset(root);
}

fn applyOperandMove(paths: []const nir.Place, offset: usize, f: *const nir.NirFn, op: nir.Operand, cur_must: *BitSet, cur_may: *BitSet) void {
    if (op != .move) return;
    const p = op.move;
    if (p.projs.len == 0 and p.root == .local and f.getLocal(p.root.local).usage == .copy) return;
    updatePlace(paths, offset, f.locals.len, p, cur_must, cur_may, false);
}

fn checkRequirements(
    gpa: std.mem.Allocator,
    mod: *const nir.NirModule,
    callee_sum: *const FnSummary,
    must: BitSet,
    local_count: usize,
    span: base.Span,
    interner: ?*const Interner,
    diags: ?*DiagnosticBag,
    requires_init: ?*BitSet,
) !void {
    for (callee_sum.requires_init.items) |sid| {
        if (must.isSet(local_count + sid.index())) continue;
        if (requires_init) |set| set.set(sid.index());
        if (diags) |db| try db.addError(
            gpa,
            .late_static_uninit,
            span,
            "callee reads `late static` `{s}` which is not must-initialized here",
            .{interner.?.resolve(mod.statics.items[sid.index()].name)},
        );
    }
}

fn transferBlock(
    gpa: std.mem.Allocator,
    paths: []const nir.Place,
    mod: *const nir.NirModule,
    f: *const nir.NirFn,
    bi: usize,
    summaries: []const FnSummary,
    cur_must: *BitSet,
    cur_may: *BitSet,
    local_count: usize,
    interner: ?*const Interner,
    diags: ?*DiagnosticBag,
    requires_init: ?*BitSet,
    drop_decisions: ?*std.ArrayList(DropDecision),
    call_inits: ?*std.ArrayList(CallInit),
) !void {
    for (f.blocks[bi].stmts) |stmt| {
        switch (stmt.kind) {
            .assign => |a| {
                // First check & consume operands in rvalue
                switch (a.rvalue) {
                    .use => |op| {
                        try checkOperandInit(gpa, paths, mod, f, op, cur_must.*, local_count, stmt.span, interner, diags, requires_init);
                        applyOperandMove(paths, local_count + mod.statics.items.len, f, op, cur_must, cur_may);
                    },
                    .binary => |b| {
                        try checkOperandInit(gpa, paths, mod, f, b.lhs, cur_must.*, local_count, stmt.span, interner, diags, requires_init);
                        try checkOperandInit(gpa, paths, mod, f, b.rhs, cur_must.*, local_count, stmt.span, interner, diags, requires_init);
                        applyOperandMove(paths, local_count + mod.statics.items.len, f, b.lhs, cur_must, cur_may);
                        applyOperandMove(paths, local_count + mod.statics.items.len, f, b.rhs, cur_must, cur_may);
                    },
                    .unary => |u| {
                        try checkOperandInit(gpa, paths, mod, f, u.operand, cur_must.*, local_count, stmt.span, interner, diags, requires_init);
                        applyOperandMove(paths, local_count + mod.statics.items.len, f, u.operand, cur_must, cur_may);
                    },
                    .aggregate => |ag| {
                        for (ag.fields) |op| {
                            try checkOperandInit(gpa, paths, mod, f, op, cur_must.*, local_count, stmt.span, interner, diags, requires_init);
                            applyOperandMove(paths, local_count + mod.statics.items.len, f, op, cur_must, cur_may);
                        }
                    },
                    .box_new => |bn| {
                        try checkOperandInit(gpa, paths, mod, f, bn.inner, cur_must.*, local_count, stmt.span, interner, diags, requires_init);
                        applyOperandMove(paths, local_count + mod.statics.items.len, f, bn.inner, cur_must, cur_may);
                    },
                    .borrow => |br| {
                        if (br.kind != .out) {
                            try checkOperandInit(gpa, paths, mod, f, .{ .copy = br.place }, cur_must.*, local_count, stmt.span, interner, diags, requires_init);
                        }
                    },
                    .reborrow => |rb| {
                        try checkOperandInit(gpa, paths, mod, f, .{ .copy = nir.Place.local(rb.source_view) }, cur_must.*, local_count, stmt.span, interner, diags, requires_init);
                    },
                    .mmio_read, .len_of => |p| {
                        try checkOperandInit(gpa, paths, mod, f, .{ .copy = p }, cur_must.*, local_count, stmt.span, interner, diags, requires_init);
                    },
                }

                // Then initialize dest move path!
                updatePlace(paths, local_count + mod.statics.items.len, local_count, a.dest, cur_must, cur_may, true);
            },
            .box_unbox => |bu| {
                try checkOperandInit(gpa, paths, mod, f, .{ .move = nir.Place.local(bu.src) }, cur_must.*, local_count, stmt.span, interner, diags, requires_init);
                cur_must.unset(bu.src.index());
                cur_may.unset(bu.src.index());
                cur_must.set(bu.dest.index());
                cur_may.set(bu.dest.index());
            },
            .call => |c| {
                for (c.args) |arg| {
                    try checkOperandInit(gpa, paths, mod, f, arg, cur_must.*, local_count, stmt.span, interner, diags, requires_init);
                    applyOperandMove(paths, local_count + mod.statics.items.len, f, arg, cur_must, cur_may);
                }
                if (c.callee == .direct or (c.callee == .intrinsic and c.callee.intrinsic == .irq_enable)) {
                    if (call_inits) |list| {
                        try list.ensureUnusedCapacity(gpa, 1);
                        list.appendAssumeCapacity(.{ .callee = if (c.callee == .direct) c.callee.direct else null, .initialized = try cur_must.clone(gpa) });
                    }
                }
                if (c.callee == .direct) {
                    const callee_sum = &summaries[c.callee.direct.index()];
                    try checkRequirements(gpa, mod, callee_sum, cur_must.*, local_count, stmt.span, interner, diags, requires_init);
                    // Postcondition: add callee's `init` targets to must/may!
                    for (callee_sum.init.items) |it| {
                        switch (it) {
                            .late_static => |sid| {
                                cur_must.set(local_count + sid.index());
                                cur_may.set(local_count + sid.index());
                            },
                            .out_param => |pidx| {
                                if (pidx < c.args.len) {
                                    // Mark the target of `&out` arg initialized if identifiable
                                    const arg = c.args[pidx];
                                    const p_opt: ?nir.Place = switch (arg) {
                                        .copy => |p| p,
                                        .move => |p| p,
                                        .constant => null,
                                    };
                                    if (p_opt) |p| {
                                        const target = if (p.root == .local and p.projs.len == 0) f.getLocal(p.root.local).out_target orelse p else p;
                                        updatePlace(paths, local_count + mod.statics.items.len, local_count, target, cur_must, cur_may, true);
                                    }
                                }
                            },
                        }
                    }
                }
                updatePlace(paths, local_count + mod.statics.items.len, local_count, c.dest, cur_must, cur_may, true);
            },
            .drop => |dr| {
                const l = f.getLocal(dr.local);
                if (l.usage == .affine) {
                    const strat: DropStrategy = if (cur_must.isSet(dr.local.index()))
                        .static_drop
                    else if (!cur_may.isSet(dr.local.index()))
                        .noop
                    else
                        .drop_flag;
                    if (drop_decisions) |dd| {
                        try dd.append(gpa, .{ .point = stmt.point, .local = dr.local, .strategy = strat });
                    }
                    cur_must.unset(dr.local.index());
                    cur_may.unset(dr.local.index());
                }
            },
            .scope_end => |lid| {
                const l = f.getLocal(lid);
                // Linear value rule (design doc p. 4 & 9):
                // If `may-init` at scope end (or any exit edge), ERROR! Linear values have NO drop flag!
                if (l.usage == .linear and !(l.is_param and l.pass_mode == .out_view) and cur_may.isSet(lid.index())) {
                    if (diags) |db| {
                        try db.addError(
                            gpa,
                            .linear_not_consumed,
                            stmt.span,
                            "linear value `{s}` leaves scope without being explicitly consumed",
                            .{interner.?.resolve(l.name)},
                        );
                    }
                }
                if (!(l.is_param and (l.pass_mode == .mut_view or l.pass_mode == .out_view))) {
                    updatePlace(paths, local_count + mod.statics.items.len, local_count, nir.Place.local(lid), cur_must, cur_may, false);
                }
            },
            .activate_two_phase, .nop => {},
        }
    }
}
