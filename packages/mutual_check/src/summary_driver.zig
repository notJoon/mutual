const std = @import("std");
const builtin = @import("builtin");
const base = @import("mutual_base");
const types = @import("mutual_types");
const nir = @import("mutual_nir");
const init_mod = @import("init.zig");
const origin_mod = @import("origin.zig");
const liveness_mod = @import("liveness.zig");
const conflict_mod = @import("conflict.zig");

const DiagnosticBag = base.DiagnosticBag;
const Interner = base.Interner;
const FnSummary = types.FnSummary;
const OriginSlot = types.OriginSlot;

pub const CellReuseSite = struct {
    fn_id: types.FnId,
    unbox_point: nir.StmtPoint,
    box_new_point: nir.StmtPoint,
    reused_local: nir.NirLocalId,
};

/// Certified, borrow-checked NIR module produced EXCLUSIVELY by Layer 5 & 6 (`mutual_check`).
/// Downstream layers (`mutual_mono`, `mutual_codegen`) accept ONLY `CheckedNirModule`.
pub const CheckedNirModule = struct {
    nir_mod: *const nir.NirModule,
    summaries: []FnSummary,
    drop_plans: [][]init_mod.DropDecision,
    cell_reuses: []CellReuseSite,

    pub fn deinit(self: *CheckedNirModule, gpa: std.mem.Allocator) void {
        for (self.summaries) |*s| s.deinit(gpa);
        gpa.free(self.summaries);
        for (self.drop_plans) |dp| gpa.free(dp);
        gpa.free(self.drop_plans);
        gpa.free(self.cell_reuses);
    }

    pub fn summaryOf(self: *const CheckedNirModule, id: types.FnId) *const FnSummary {
        return &self.summaries[id.index()];
    }
};

/// Build the declared (or conservative default) public/bodyless contract for `ret` and `flow`.
fn initDeclaredContractSummary(gpa: std.mem.Allocator, f: *const nir.NirFn, sum: *FnSummary) !void {
    if (f.declared_bounds.has_from_clause) {
        for (f.declared_bounds.from_slots) |entry| {
            _ = try sum.addRetOrigin(gpa, entry);
        }
    } else if (f.ret_is_view) {
        // Unified public / bodyless conservative default: all view parameter slots!
        for (0..f.param_count) |pi| {
            const pl = f.getLocal(@fromBackingInt(@intCast(@as(u32, @intCast(pi)))));
            if (!pl.is_view) continue;
            _ = try sum.addRet(gpa, .{ .param = @intCast(pi) });
            if (pl.content_origin_var != .none) {
                _ = try sum.addRet(gpa, .{ .content = @intCast(pi) });
            }
            if (pl.pass_mode != .owned) {
                _ = try sum.addRet(gpa, OriginSlot.pointee(@intCast(pi), &.{}));
            }
        }
    }
    // Conservative `flow` contract for bodyless (`extern fn` / trait methods) and `pub fn`:
    // any view parameter may flow into any `&mut V` parameter's content!
    for (0..f.param_count) |di| {
        const dst = f.getLocal(@fromBackingInt(@intCast(@as(u32, @intCast(di)))));
        if (dst.pass_mode != .mut_view or dst.content_origin_var == .none) continue;
        const dst_slot = OriginSlot{ .content = @intCast(di) };
        for (0..f.param_count) |si| {
            if (si == di) continue;
            const src = f.getLocal(@fromBackingInt(@intCast(@as(u32, @intCast(si)))));
            if (!src.is_view) continue;
            _ = try sum.addFlow(gpa, .{ .from = .{ .param = @intCast(si) }, .to = dst_slot });
            if (src.content_origin_var != .none) {
                _ = try sum.addFlow(gpa, .{ .from = .{ .content = @intCast(si) }, .to = dst_slot });
            }
        }
    }
}

/// Stage 5 & 6 entry point:
/// 1. Compute Tarjan SCCs on module call graph CSR (bottom-up: callees first)
/// 2. Upward `may` fixpoint (`ret`, `flow`) — private functions infer precisely;
///    `pub` functions and bodyless declarations expose ONLY their declared contract!
/// 3. Downward `must` fixpoint (`init` for `&out` params)
/// 4. Debug-mode fixpoint stability assertion
/// 5. Intra-procedural 4-phase check (diagnostics emitted ONLY here!) + drop/reuse elaboration
pub fn checkModule(
    gpa: std.mem.Allocator,
    mod: *const nir.NirModule,
    interner: *const Interner,
    diags: *DiagnosticBag,
) !CheckedNirModule {
    const fn_count = mod.fns.items.len;
    const summaries = try gpa.alloc(FnSummary, fn_count);
    errdefer {
        for (summaries) |*s| s.deinit(gpa);
        gpa.free(summaries);
    }

    for (mod.fns.items, 0..) |*f, i| {
        summaries[i] = .{
            .is_pub = f.is_pub,
            .declared = f.declared_bounds,
        };
        // Both bodyless declarations (`extern fn` / trait methods) AND `pub fn`
        // expose ONLY their declared `from` contract (or conservative default) to callers!
        if (!f.has_body or f.is_pub) {
            try initDeclaredContractSummary(gpa, f, &summaries[i]);
        }
    }

    // Step 1: SCC condensation of module call graph CSR (bottom-up: callees first)
    var scc = try base.tarjanScc(gpa, mod.call_graph_csr);
    defer scc.deinit(gpa);

    for (0..scc.compCount()) |cid| {
        const members = scc.components.slice(cid);

        // Step 2: Upward `may` fixpoint within SCC (private `ret` + all `flow`)
        var may_changed = true;
        var may_iter: usize = 0;
        while (may_changed and may_iter < 64) : (may_iter += 1) {
            may_changed = false;
            for (members) |fn_idx| {
                const f = &mod.fns.items[fn_idx];
                if (!f.has_body) continue;
                const c = try updateMaySummary(gpa, mod, f, summaries, &summaries[fn_idx]);
                if (c) may_changed = true;
            }
        }

        // Step 3: Downward `must` fixpoint within SCC (`init` for `&out` params)
        for (members) |fn_idx| {
            if (mod.fns.items[fn_idx].has_body) {
                summaries[fn_idx].init_is_top = true;
                summaries[fn_idx].init.clearRetainingCapacity();
            } else {
                // Bodyless `&out` contract: all `&out` parameters are initialized on normal return
                const f = &mod.fns.items[fn_idx];
                for (0..f.param_count) |pi| {
                    if (f.getLocal(@fromBackingInt(@intCast(@as(u32, @intCast(pi))))).pass_mode == .out_view) {
                        _ = try summaries[fn_idx].addInit(gpa, .{ .out_param = @intCast(pi) });
                    }
                }
            }
        }
        var must_changed = true;
        var must_iter: usize = 0;
        while (must_changed and must_iter < 64) : (must_iter += 1) {
            must_changed = false;
            for (members) |fn_idx| {
                const f = &mod.fns.items[fn_idx];
                if (!f.has_body) continue;
                const c = try updateMustSummary(gpa, mod, f, summaries, interner, &summaries[fn_idx]);
                if (c) must_changed = true;
            }
        }

        // Debug assertion: re-running finalized summary must not change anything
        if (builtin.mode == .debug) {
            for (members) |fn_idx| {
                const f = &mod.fns.items[fn_idx];
                if (!f.has_body) continue;
                var clone_sum = try summaries[fn_idx].clone(gpa);
                defer clone_sum.deinit(gpa);
                const c1 = try updateMaySummary(gpa, mod, f, summaries, &clone_sum);
                std.debug.assert(!c1);
            }
        }
    }

    // Step 4 & Stage 6: Final 4-phase check pass (diagnostics emitted ONLY here!) + drop/reuse elaboration
    const drop_plans = try gpa.alloc([]init_mod.DropDecision, fn_count);
    errdefer {
        for (drop_plans) |dp| gpa.free(dp);
        gpa.free(drop_plans);
    }
    @memset(drop_plans, &.{});

    var cell_reuses: std.ArrayList(CellReuseSite) = .empty;
    errdefer cell_reuses.deinit(gpa);

    for (mod.fns.items, 0..) |*f, fi| {
        if (!f.has_body) continue;

        var init_res = try init_mod.analyzeInit(gpa, mod, f, summaries, interner, diags);
        defer init_res.deinit(gpa);
        drop_plans[fi] = try gpa.dupe(init_mod.DropDecision, init_res.drop_decisions.items);

        var origin_res = try origin_mod.analyzeOrigin(gpa, mod, f, summaries);
        defer origin_res.deinit(gpa);

        var live_res = try liveness_mod.analyzeLiveness(gpa, f);
        defer live_res.deinit(gpa);

        try conflict_mod.checkConflicts(gpa, mod, f, &origin_res, &live_res, summaries, interner, diags);

        try detectCellReuse(gpa, f, &cell_reuses);
    }

    return .{
        .nir_mod = mod,
        .summaries = summaries,
        .drop_plans = drop_plans,
        .cell_reuses = try cell_reuses.toOwnedSlice(gpa),
    };
}

fn updateMaySummary(
    gpa: std.mem.Allocator,
    mod: *const nir.NirModule,
    f: *const nir.NirFn,
    all_summaries: []const FnSummary,
    target: *FnSummary,
) !bool {
    var changed = false;

    var origin_res = try origin_mod.analyzeOrigin(gpa, mod, f, all_summaries);
    defer origin_res.deinit(gpa);

    // Only private functions infer `ret` and `flow` from their body!
    // `pub` functions expose ONLY their declared contract (or conservative default).
    if (!f.is_pub) {
        for (origin_res.inferred_ret.items) |entry| {
            if (try target.addRetOrigin(gpa, entry)) changed = true;
        }
        for (origin_res.inferred_flow.items) |pair| {
            if (try target.addFlow(gpa, pair)) changed = true;
        }
    }

    return changed;
}

fn updateMustSummary(
    gpa: std.mem.Allocator,
    mod: *const nir.NirModule,
    f: *const nir.NirFn,
    all_summaries: []const FnSummary,
    interner: *const Interner,
    target: *FnSummary,
) !bool {
    var init_res = try init_mod.analyzeInit(gpa, mod, f, all_summaries, interner, null);
    defer init_res.deinit(gpa);

    if (init_res.ret_init_is_top) {
        return false;
    }

    var new_init: std.ArrayList(types.InitTarget) = .empty;
    defer new_init.deinit(gpa);

    for (0..f.param_count) |pi| {
        const l = f.getLocal(@fromBackingInt(@intCast(@as(u32, @intCast(pi)))));
        if (l.pass_mode == .out_view and init_res.ret_must_init.isSet(pi)) {
            try new_init.append(gpa, .{ .out_param = @intCast(pi) });
        }
    }

    if (target.init_is_top) {
        target.init_is_top = false;
        target.init.clearRetainingCapacity();
        try target.init.appendSlice(gpa, new_init.items);
        return true;
    }
    if (target.init.items.len != new_init.items.len) {
        target.init.clearRetainingCapacity();
        try target.init.appendSlice(gpa, new_init.items);
        return true;
    }
    for (target.init.items) |old_t| {
        var found = false;
        for (new_init.items) |nt| if (old_t.eql(nt)) {
            found = true;
            break;
        };
        if (!found) {
            target.init.clearRetainingCapacity();
            try target.init.appendSlice(gpa, new_init.items);
            return true;
        }
    }
    return false;
}

fn detectCellReuse(gpa: std.mem.Allocator, f: *const nir.NirFn, out: *std.ArrayList(CellReuseSite)) !void {
    var available_unbox: ?struct { point: nir.StmtPoint, local: nir.NirLocalId } = null;
    for (f.blocks) |blk| {
        for (blk.stmts) |stmt| {
            switch (stmt.kind) {
                .box_unbox => |bu| {
                    available_unbox = .{ .point = stmt.point, .local = bu.src };
                },
                .assign => |a| {
                    if (a.rvalue == .box_new) {
                        if (available_unbox) |ub| {
                            try out.append(gpa, .{
                                .fn_id = f.id,
                                .unbox_point = ub.point,
                                .box_new_point = stmt.point,
                                .reused_local = ub.local,
                            });
                            available_unbox = null;
                        }
                    }
                },
                else => {},
            }
        }
    }
}
