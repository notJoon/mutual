const std = @import("std");
const base = @import("mutual_base");
const types = @import("mutual_types");
const nir = @import("mutual_nir");

const BitSet = base.BitSet;
const DenseBitMatrix = base.DenseBitMatrix;
const DiagnosticBag = base.DiagnosticBag;
const Interner = base.Interner;
const FnSummary = types.FnSummary;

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
    /// Drop elaboration decisions for every affine drop statement
    drop_decisions: std.ArrayList(DropDecision) = .empty,
    /// Move path counts: [0..local_count) = locals, [local_count..local_count+static_count) = immutable statics
    local_count: usize,
    static_count: usize,

    pub fn deinit(self: *InitResult, gpa: std.mem.Allocator) void {
        self.must_in.deinit(gpa);
        self.may_in.deinit(gpa);
        self.ret_must_init.deinit(gpa);
        self.drop_decisions.deinit(gpa);
    }
};

/// Forward Initialization Analysis (`must-init` and `may-init`).
/// Runs both in downward `must` fixpoint (`diags == null`) and final check pass (`diags != null`).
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
    var has_normal_return = false;

    if (block_count == 0) {
        return .{
            .must_in = must_in,
            .may_in = may_in,
            .ret_init_is_top = true,
            .ret_must_init = ret_must_init,
            .local_count = local_count,
            .static_count = static_count,
        };
    }

    // Entry block initial state:
    // - Parameters are initialized EXCEPT `&out` parameters (which start uninitialized!)
    // - All immutable statics are always initialized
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
    for (0..static_count) |si| {
        entry_must.set(local_count + si);
        entry_may.set(local_count + si);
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

            try transferBlock(gpa, paths, mod, f, bi, summaries, &cur_must, &cur_may, local_count, null, null, null);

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
            &drop_decisions,
        );

        const term = f.blocks[bi].terminator;
        switch (term.kind) {
            .branch => |br| try checkOperandInit(gpa, paths, mod, f, br.cond, cur_must, local_count, term.span, interner, diags),
            .switch_int => |sw| try checkOperandInit(gpa, paths, mod, f, sw.discr, cur_must, local_count, term.span, interner, diags),
            .tail_call => |tc| {
                for (tc.args) |arg| {
                    try checkOperandInit(gpa, paths, mod, f, arg, cur_must, local_count, term.span, interner, diags);
                    applyOperandMove(paths, local_count + static_count, f, arg, &cur_must, &cur_may);
                }
                if (tc.callee == .direct) {
                    const callee_sum = &summaries[tc.callee.direct.index()];
                    for (callee_sum.init.items) |it| {
                        const pidx = it.out_param;
                        if (pidx < tc.args.len) {
                            const p_opt: ?nir.Place = switch (tc.args[pidx]) {
                                .copy => |p| p,
                                .move => |p| p,
                                .constant => null,
                            };
                            if (p_opt) |p| {
                                const target = if (p.root == .local and p.projs.len == 0) f.getLocal(p.root.local).out_target orelse p else p;
                                updatePlace(paths, local_count + static_count, local_count, target, &cur_must, &cur_may, true);
                            }
                        }
                    }
                }
                has_normal_return = true;
                _ = ret_must_init.intersectWith(cur_must);
                if (diags) |db| {
                    try checkReturnParamInit(gpa, paths, f, cur_must, local_count, static_count, term.span, interner, db);
                }
            },
            .return_val => |rv| {
                if (rv) |op| {
                    try checkOperandInit(gpa, paths, mod, f, op, cur_must, local_count, term.span, interner, diags);
                }
                has_normal_return = true;
                _ = ret_must_init.intersectWith(cur_must);

                if (diags) |db| {
                    try checkReturnParamInit(gpa, paths, f, cur_must, local_count, static_count, term.span, interner, db);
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
        .drop_decisions = drop_decisions,
        .local_count = local_count,
        .static_count = static_count,
    };
}

fn checkReturnParamInit(
    gpa: std.mem.Allocator,
    paths: []const nir.Place,
    f: *const nir.NirFn,
    cur_must: BitSet,
    local_count: usize,
    static_count: usize,
    span: base.Span,
    interner: *const Interner,
    db: *DiagnosticBag,
) !void {
    for (f.locals, 0..) |l, li| {
        if (!l.is_param) continue;
        if (l.pass_mode == .out_view and !cur_must.isSet(li)) {
            try db.addError(gpa, .out_param_uninit, span, "`&out` parameter `{s}` is not initialized on all return paths", .{interner.resolve(l.name)});
        } else if (l.pass_mode == .mut_view) {
            for (paths, 0..) |p, pi| {
                if (p.root == .local and p.root.local.index() == li and p.projs.len > 0 and p.projs[0] == .deref and !cur_must.isSet(local_count + static_count + pi)) {
                    try db.addError(gpa, .mut_ref_uninit_on_return, span, "`&mut` parameter `{s}` target left uninitialized on return", .{interner.resolve(l.name)});
                    break;
                }
            }
        }
    }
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
        if (diags) |db| {
            const intr = interner.?;
            switch (place.root) {
                .local => |lid| {
                    const l = f.getLocal(lid);
                    if (l.name != .empty) {
                        try db.addError(gpa, .use_of_moved_value, span, "use of moved or uninitialized value `{s}`", .{intr.resolve(l.name)});
                    }
                },
                .static_var => {},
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

fn isLinearWithArgs(arena: *const types.TypeArena, ty: types.MonoTypeId, type_args: []const types.MonoTypeId, depth: u8) bool {
    if (depth > 32) return false;
    return switch (arena.getMono(ty)) {
        .type_param => |tp| if (tp.index < type_args.len) arena.isLinear(type_args[tp.index]) else tp.allow_linear,
        .tuple => |es| blk: {
            for (es) |e| if (isLinearWithArgs(arena, e, type_args, depth + 1)) break :blk true;
            break :blk false;
        },
        .array => |a| isLinearWithArgs(arena, a.elem, type_args, depth + 1),
        .slice => |e| isLinearWithArgs(arena, e, type_args, depth + 1),
        .named => |n| blk: {
            const td = arena.getTypeDef(n.def);
            if (td.is_linear) break :blk true;
            for (n.args) |a| if (isLinearWithArgs(arena, a, type_args, depth + 1)) break :blk true;
            break :blk arena.isLinear(ty);
        },
        else => arena.isLinear(ty),
    };
}

fn placeMayBeLinear(mod: *const nir.NirModule, root_ty: types.MonoTypeId, projs: []const nir.Projection) bool {
    const arena = mod.type_arena orelse return false;
    var cur = root_ty;
    var cur_args: []const types.MonoTypeId = &.{};
    for (projs) |proj| {
        switch (proj) {
            .deref => switch (arena.getMono(cur)) {
                .ref_ty => |r| cur = r.inner,
                .raw_ptr => |r| cur = r.inner,
                .named => |n| {
                    const td = arena.getTypeDef(n.def);
                    if ((td.builtin == .box_ty or td.builtin == .mmio_ty) and n.args.len >= 1) {
                        cur = n.args[0];
                        cur_args = &.{};
                    } else return false;
                },
                else => return false,
            },
            .field => |fi| {
                while (true) {
                    switch (arena.getMono(cur)) {
                        .ref_ty => |r| cur = r.inner,
                        .named => |n| {
                            const td = arena.getTypeDef(n.def);
                            if ((td.builtin == .box_ty or td.builtin == .mmio_ty) and n.args.len >= 1) {
                                cur = n.args[0];
                                cur_args = &.{};
                                continue;
                            }
                            break;
                        },
                        else => break,
                    }
                }
                switch (arena.getMono(cur)) {
                    .tuple => |es| {
                        if (fi >= es.len) return false;
                        cur = es[fi];
                    },
                    .named => |n| {
                        const td = arena.getTypeDef(n.def);
                        if (fi >= td.fields.len) return false;
                        cur = td.fields[fi].ty;
                        cur_args = n.args;
                        if (arena.getMono(cur) == .type_param) {
                            const tp = arena.getMono(cur).type_param;
                            if (tp.index < cur_args.len) {
                                cur = cur_args[tp.index];
                                cur_args = &.{};
                            }
                        }
                    },
                    else => return false,
                }
            },
            .index => switch (arena.getMono(cur)) {
                .slice => |e| cur = e,
                .array => |a| cur = a.elem,
                .named => |n| {
                    const td = arena.getTypeDef(n.def);
                    if (td.builtin == .vec_ty and n.args.len >= 1) {
                        cur = n.args[0];
                        cur_args = &.{};
                    } else return false;
                },
                else => return false,
            },
        }
    }
    return isLinearWithArgs(arena, cur, cur_args, 0);
}

fn placeMayInit(paths: []const nir.Place, offset: usize, local_count: usize, p: nir.Place, cur_may: BitSet) bool {
    var matched = false;
    var any_may = false;
    for (paths, 0..) |leaf, i| {
        if (p.overlaps(leaf)) {
            matched = true;
            if (cur_may.isSet(offset + i)) any_may = true;
        }
    }
    if (matched) return any_may;
    return cur_may.isSet(pathIndexOfPlace(p, local_count));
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
    drop_decisions: ?*std.ArrayList(DropDecision),
) !void {
    for (f.blocks[bi].stmts) |stmt| {
        switch (stmt.kind) {
            .assign => |a| {
                switch (a.rvalue) {
                    .use => |op| {
                        try checkOperandInit(gpa, paths, mod, f, op, cur_must.*, local_count, stmt.span, interner, diags);
                        applyOperandMove(paths, local_count + mod.statics.items.len, f, op, cur_must, cur_may);
                    },
                    .binary => |b| {
                        try checkOperandInit(gpa, paths, mod, f, b.lhs, cur_must.*, local_count, stmt.span, interner, diags);
                        try checkOperandInit(gpa, paths, mod, f, b.rhs, cur_must.*, local_count, stmt.span, interner, diags);
                        applyOperandMove(paths, local_count + mod.statics.items.len, f, b.lhs, cur_must, cur_may);
                        applyOperandMove(paths, local_count + mod.statics.items.len, f, b.rhs, cur_must, cur_may);
                    },
                    .unary => |u| {
                        try checkOperandInit(gpa, paths, mod, f, u.operand, cur_must.*, local_count, stmt.span, interner, diags);
                        applyOperandMove(paths, local_count + mod.statics.items.len, f, u.operand, cur_must, cur_may);
                    },
                    .aggregate => |ag| {
                        for (ag.fields) |op| {
                            try checkOperandInit(gpa, paths, mod, f, op, cur_must.*, local_count, stmt.span, interner, diags);
                            applyOperandMove(paths, local_count + mod.statics.items.len, f, op, cur_must, cur_may);
                        }
                    },
                    .box_new => |bn| {
                        try checkOperandInit(gpa, paths, mod, f, bn.inner, cur_must.*, local_count, stmt.span, interner, diags);
                        applyOperandMove(paths, local_count + mod.statics.items.len, f, bn.inner, cur_must, cur_may);
                    },
                    .borrow => |br| {
                        if (br.kind != .out) {
                            try checkOperandInit(gpa, paths, mod, f, .{ .copy = br.place }, cur_must.*, local_count, stmt.span, interner, diags);
                        }
                    },
                    .reborrow => |rb| {
                        try checkOperandInit(gpa, paths, mod, f, .{ .copy = nir.Place.local(rb.source_view) }, cur_must.*, local_count, stmt.span, interner, diags);
                    },
                    .mmio_read, .len_of => |p| {
                        try checkOperandInit(gpa, paths, mod, f, .{ .copy = p }, cur_must.*, local_count, stmt.span, interner, diags);
                    },
                }

                // Overwriting a live linear value (direct local, field, or through `&mut`) is an error!
                if (diags) |db| {
                    if (a.dest.root == .local) {
                        const dl = f.getLocal(a.dest.root.local);
                        if (a.dest.projs.len == 0) {
                            if (dl.usage == .linear and cur_may.isSet(dl.id.index()) and dl.name != .empty) {
                                try db.addError(gpa, .linear_not_consumed, stmt.span, "cannot overwrite live linear value `{s}`", .{interner.?.resolve(dl.name)});
                            }
                        } else if (placeMayBeLinear(mod, dl.ty, a.dest.projs) and placeMayInit(paths, local_count + mod.statics.items.len, local_count, a.dest, cur_may.*) and !(dl.is_param and dl.pass_mode == .out_view)) {
                            try db.addError(gpa, .linear_not_consumed, stmt.span, "cannot overwrite live linear value through `{s}`", .{interner.?.resolve(dl.name)});
                        }
                    }
                }

                updatePlace(paths, local_count + mod.statics.items.len, local_count, a.dest, cur_must, cur_may, true);
            },
            .box_unbox => |bu| {
                try checkOperandInit(gpa, paths, mod, f, .{ .move = nir.Place.local(bu.src) }, cur_must.*, local_count, stmt.span, interner, diags);
                cur_must.unset(bu.src.index());
                cur_may.unset(bu.src.index());
                cur_must.set(bu.dest.index());
                cur_may.set(bu.dest.index());
            },
            .call => |c| {
                for (c.args) |arg| {
                    try checkOperandInit(gpa, paths, mod, f, arg, cur_must.*, local_count, stmt.span, interner, diags);
                    applyOperandMove(paths, local_count + mod.statics.items.len, f, arg, cur_must, cur_may);
                }
                if (c.callee == .direct) {
                    const callee_sum = &summaries[c.callee.direct.index()];
                    for (callee_sum.init.items) |it| {
                        const pidx = it.out_param;
                        if (pidx < c.args.len) {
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
                if (l.usage == .linear and !(l.is_param and l.pass_mode == .out_view) and cur_may.isSet(lid.index())) {
                    if (diags) |db| {
                        const label: []const u8 = if (l.name != .empty) interner.?.resolve(l.name) else "<temporary>";
                        try db.addError(
                            gpa,
                            .linear_not_consumed,
                            stmt.span,
                            "linear value `{s}` leaves scope without being explicitly consumed",
                            .{label},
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
