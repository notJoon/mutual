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
const EffectSet = types.EffectSet;

pub const CellReuseSite = struct {
    fn_id: types.FnId,
    unbox_point: nir.StmtPoint,
    box_new_point: nir.StmtPoint,
    reused_local: nir.NirLocalId,
};

/// Certified, borrow-checked NIR module produced EXCLUSIVELY by Layer 5 & 6 (`mutual_check`).
/// Downstream layers (`mutual_mono`, `mutual_codegen`, `mutual_link`) accept ONLY `CheckedNirModule`,
/// making it type-impossible to skip borrow checking or summary verification!
pub const CheckedNirModule = struct {
    /// Non-owning pointer to the verified NirModule (lifetime tied to caller/pipeline)
    nir_mod: *const nir.NirModule,
    /// Finalized per-function summaries (indexed by FnId.index())
    summaries: []FnSummary,
    /// Stage 6 drop elaboration decisions per function
    drop_plans: [][]init_mod.DropDecision,
    /// Stage 6 static cell-reuse sites (FP in-place update without refcounting!)
    cell_reuses: []CellReuseSite,
    /// Per-function snapshots of `late static` must-init bitsets at `irq_enable` call sites (for Stage 9)
    call_inits: [][]init_mod.CallInit,

    pub fn deinit(self: *CheckedNirModule, gpa: std.mem.Allocator) void {
        for (self.summaries) |*s| s.deinit(gpa);
        gpa.free(self.summaries);
        for (self.drop_plans) |dp| gpa.free(dp);
        gpa.free(self.drop_plans);
        gpa.free(self.cell_reuses);
        for (self.call_inits) |arr| {
            for (arr) |*bs| bs.deinit(gpa);
            gpa.free(arr);
        }
        gpa.free(self.call_inits);
    }

    pub fn summaryOf(self: *const CheckedNirModule, id: types.FnId) *const FnSummary {
        return &self.summaries[id.index()];
    }
};

/// Stage 5 & 6 entry point:
/// 1. Compute Tarjan SCCs on module call graph CSR (bottom-up: callees first)
/// 2. Upward `may` fixpoint (`ret`, `flow`, `rd`, `wr`, `fx`, `calls`)
/// 3. Downward `must` fixpoint (`init` for `late static` & `&out` params)
/// 4. Debug-mode fixpoint stability assertion (design doc p. 17)
/// 5. Intra-procedural 4-phase check (diagnostics emitted ONLY here!)
/// 6. Stage 6: marker bounds (`#[interrupt]`, `uses(...)`), drop elaboration, cell reuse, API lock check
pub fn checkModule(
    gpa: std.mem.Allocator,
    mod: *const nir.NirModule,
    interner: *const Interner,
    diags: *DiagnosticBag,
    locked_api: ?[]const LockedFnApi,
) !CheckedNirModule {
    const fn_count = mod.fns.items.len;
    const summaries = try gpa.alloc(FnSummary, fn_count);
    errdefer {
        for (summaries) |*s| s.deinit(gpa);
        gpa.free(summaries);
    }

    // Initialize summaries
    for (mod.fns.items, 0..) |*f, i| {
        summaries[i] = .{
            .is_pub = f.is_pub,
            .declared = f.declared_bounds,
        };
        if (!f.has_body) {
            // Bodyless declaration (extern / trait method): summary = declared upper bound (p. 12)!
            // Default: ret/flow = all slots, fx = all (unless constrained), rd/wr = uses(...) or empty
            const bounds = f.declared_bounds;
            const count = if (bounds.has_from_clause) bounds.from_slots.len else f.param_count;
            for (0..count) |j| {
                const bound = if (bounds.has_from_clause) bounds.from_slots[j] else OriginSlot{ .param = @intCast(j) };
                if (bound == .param and bound.param < f.locals.len and f.locals[bound.param].pass_mode == .owned) {
                    _ = try summaries[i].addRet(gpa, bound);
                    continue;
                }
                var slot = if (bound == .param) OriginSlot.pointee(bound.param, &.{}) else bound;
                // A declaration bounds the result to a subtree, not necessarily its root.
                if (slot == .param_deref) {
                    slot.param_deref.widened = true;
                    const pi = slot.param_deref.param;
                    if (pi < f.locals.len and f.locals[pi].content_origin_var != .none)
                        _ = try summaries[i].addRet(gpa, .{ .content = pi });
                }
                _ = try summaries[i].addRet(gpa, slot);
            }
            if (f.declared_bounds.has_uses_clause) {
                for (f.declared_bounds.uses_statics) |sid| {
                    if (mod.statics.items[sid.index()].is_late) try summaries[i].requires_init.append(gpa, sid);
                    _ = try summaries[i].addRd(gpa, sid);
                    _ = try summaries[i].addWr(gpa, sid);
                }
            }
            summaries[i].fx = EffectSet.all;
        }
    }

    // Step 1: SCC condensation of module call graph CSR (bottom-up: callees first!)
    var scc = try base.tarjanScc(gpa, mod.call_graph_csr);
    defer scc.deinit(gpa);

    for (0..scc.compCount()) |cid| {
        const members = scc.components.slice(cid);

        // Step 2: Upward `may` fixpoint within SCC (starts from empty)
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

        // Step 3: Downward `must` fixpoint within SCC (freeze may; init starts at TOP)
        for (members) |fn_idx| {
            if (mod.fns.items[fn_idx].has_body) {
                summaries[fn_idx].init_is_top = true;
                summaries[fn_idx].init.clearRetainingCapacity();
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

        // Debug assertion (design doc p. 17): re-running finalized summary MUST NOT change anything!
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

    const call_inits = try gpa.alloc([]init_mod.CallInit, fn_count);
    errdefer {
        for (call_inits) |arr| {
            for (arr) |*bs| bs.deinit(gpa);
            gpa.free(arr);
        }
        gpa.free(call_inits);
    }
    @memset(call_inits, &.{});

    var cell_reuses: std.ArrayList(CellReuseSite) = .empty;
    errdefer cell_reuses.deinit(gpa);

    for (mod.fns.items, 0..) |*f, fi| {
        if (!f.has_body) continue;

        // Initialization
        var init_res = try init_mod.analyzeInit(gpa, mod, f, summaries, interner, diags);
        defer init_res.deinit(gpa);
        drop_plans[fi] = try gpa.dupe(init_mod.DropDecision, init_res.drop_decisions.items);
        if (init_res.call_inits.items.len > 0) {
            call_inits[fi] = try init_res.call_inits.toOwnedSlice(gpa);
        }

        // Origins
        var origin_res = try origin_mod.analyzeOrigin(gpa, mod, f, summaries);
        defer origin_res.deinit(gpa);

        // View liveness
        var live_res = try liveness_mod.analyzeLiveness(gpa, f);
        defer live_res.deinit(gpa);

        // Conflicts, return bounds, two-phase borrows, global interference
        try conflict_mod.checkConflicts(gpa, mod, f, &origin_res, &live_res, summaries, interner, diags);

        // Stage 6a: Marker bound & interrupt rules (design doc p. 12)
        const sum = &summaries[fi];
        if (f.is_interrupt) {
            if (sum.fx.block or sum.fx.alloc) {
                try diags.addError(
                    gpa,
                    .interrupt_effect_violation,
                    f.span,
                    "`#[interrupt]` handler `{s}` cannot have `block` or `alloc` effects",
                    .{interner.resolve(f.name)},
                );
            }
        }
        if (!f.declared_bounds.effect_markers.satisfiedBy(sum.fx)) {
            try diags.addError(
                gpa,
                .effect_marker_violation,
                f.span,
                "function `{s}` violates declared effect marker bound",
                .{interner.resolve(f.name)},
            );
        }
        if (f.declared_bounds.has_uses_clause) {
            for (sum.rd.items) |sid| {
                if (!containsStatic(f.declared_bounds.uses_statics, sid)) {
                    try diags.addError(gpa, .summary_upper_bound_violation, f.span, "function `{s}` reads static outside declared `uses(...)` bound", .{interner.resolve(f.name)});
                }
            }
            for (sum.wr.items) |sid| {
                if (!containsStatic(f.declared_bounds.uses_statics, sid)) {
                    try diags.addError(gpa, .summary_upper_bound_violation, f.span, "function `{s}` writes static outside declared `uses(...)` bound", .{interner.resolve(f.name)});
                }
            }
        }

        // Stage 6b: Static cell reuse detection (FP Perceus-style in-place Box reuse, p. 2-3 & 15)
        try detectCellReuse(gpa, f, &cell_reuses);
    }

    // Stage 6c: API lockfile comparison for `pub` functions (design doc p. 12)
    if (locked_api) |locks| {
        for (mod.fns.items, 0..) |*f, fi| {
            if (!f.is_pub) continue;
            const fname = interner.resolve(f.name);
            for (locks) |lk| {
                if (std.mem.eql(u8, lk.name, fname)) {
                    const compat = types.checkApiLock(&lk.summary, &summaries[fi]);
                    if (compat != .compatible) {
                        try diags.addError(
                            gpa,
                            .api_breaking_change,
                            f.span,
                            "public function `{s}` summary broke API lock ({s})",
                            .{ fname, @tagName(compat) },
                        );
                    }
                    break;
                }
            }
        }
    }

    return .{
        .nir_mod = mod,
        .summaries = summaries,
        .drop_plans = drop_plans,
        .cell_reuses = try cell_reuses.toOwnedSlice(gpa),
        .call_inits = call_inits,
    };
}

fn containsStatic(slice: []const types.StaticId, target: types.StaticId) bool {
    for (slice) |s| if (s == target) return true;
    return false;
}

fn updateMaySummary(
    gpa: std.mem.Allocator,
    mod: *const nir.NirModule,
    f: *const nir.NirFn,
    all_summaries: []const FnSummary,
    target: *FnSummary,
) !bool {
    var changed = false;

    // Origin construction -> ret & flow
    var origin_res = try origin_mod.analyzeOrigin(gpa, mod, f, all_summaries);
    defer origin_res.deinit(gpa);
    for (origin_res.inferred_ret.items) |slot| {
        if (try target.addRet(gpa, slot)) changed = true;
    }
    for (origin_res.inferred_flow.items) |pair| {
        if (try target.addFlow(gpa, pair)) changed = true;
    }

    // Effects (`fx`), globals (`rd`, `wr`), and unknown callees (`calls`)
    for (f.blocks) |blk| {
        for (blk.stmts) |stmt| {
            switch (stmt.kind) {
                .assign => |a| {
                    if (a.dest.root == .static_var) {
                        if (try target.addWr(gpa, a.dest.root.static_var)) changed = true;
                    }
                    switch (a.rvalue) {
                        .use => |op| if (try collectOperandGlobalRead(gpa, op, target)) {
                            changed = true;
                        },
                        .binary => |b| {
                            if (try collectOperandGlobalRead(gpa, b.lhs, target)) changed = true;
                            if (try collectOperandGlobalRead(gpa, b.rhs, target)) changed = true;
                            // Checked arithmetic (`+`, `-`, `*`, `/`, `%`) can trap -> `panic` effect!
                            // Wrapping (`+%`, `-%`, `*%`) and saturating (`+|`, `-|`) do NOT panic!
                            switch (b.op) {
                                .add, .sub, .mul, .div, .rem => {
                                    if (target.addFx(.{ .panic = true })) changed = true;
                                },
                                else => {},
                            }
                        },
                        .unary => |u| if (try collectOperandGlobalRead(gpa, u.operand, target)) {
                            changed = true;
                        },
                        .borrow => |br| {
                            if (br.place.root == .static_var) {
                                if (try target.addRd(gpa, br.place.root.static_var)) changed = true;
                                if (br.kind != .shared) {
                                    if (try target.addWr(gpa, br.place.root.static_var)) changed = true;
                                }
                            }
                            // Indexing `v[i]` involves bounds check -> `panic` effect (p. 12 & 16)!
                            for (br.place.projs) |proj| {
                                if (proj == .index) {
                                    if (target.addFx(.{ .panic = true })) changed = true;
                                }
                            }
                        },
                        .aggregate => |ag| {
                            for (ag.fields) |op| if (try collectOperandGlobalRead(gpa, op, target)) {
                                changed = true;
                            };
                        },
                        .box_new => |bn| {
                            if (try collectOperandGlobalRead(gpa, bn.inner, target)) changed = true;
                            if (target.addFx(.{ .alloc = true })) changed = true;
                        },
                        .mmio_read, .len_of => |p| {
                            if (p.root == .static_var) {
                                if (try target.addRd(gpa, p.root.static_var)) changed = true;
                            }
                        },
                        .reborrow => {},
                    }
                },
                .call => |c| {
                    for (c.args) |op| if (try collectOperandGlobalRead(gpa, op, target)) {
                        changed = true;
                    };
                    switch (c.callee) {
                        .direct => |fid| {
                            const cs = &all_summaries[fid.index()];
                            for (cs.rd.items) |sid| if (try target.addRd(gpa, sid)) {
                                changed = true;
                            };
                            for (cs.wr.items) |sid| if (try target.addWr(gpa, sid)) {
                                changed = true;
                            };
                            if (target.addFx(cs.fx)) changed = true;
                            for (cs.calls.items) |cl| if (try target.addCall(gpa, cl)) {
                                changed = true;
                            };
                        },
                        .indirect_param => |pidx| {
                            if (try target.addCall(gpa, .{ .fn_param = pidx })) changed = true;
                        },
                        .indirect_local => {},
                        .intrinsic => |ik| switch (ik) {
                            .alloc, .vec_push => if (target.addFx(.{ .alloc = true })) {
                                changed = true;
                            },
                            .panic_abort => if (target.addFx(.{ .panic = true })) {
                                changed = true;
                            },
                            .block_yield => if (target.addFx(.{ .block = true })) {
                                changed = true;
                            },
                            .dealloc, .irq_enable, .mmio_write, .thread_spawn => {},
                        },
                    }
                },
                else => {},
            }
        }
        const term_op: ?nir.Operand = switch (blk.terminator.kind) {
            .return_val => |rv| rv,
            .branch => |br| br.cond,
            .switch_int => |sw| sw.discr,
            else => null,
        };
        if (term_op) |op| {
            if (try collectOperandGlobalRead(gpa, op, target)) changed = true;
        }
        if (blk.terminator.kind == .tail_call) {
            const tc = blk.terminator.kind.tail_call;
            if (tc.callee == .direct) {
                for (all_summaries[tc.callee.direct.index()].rd.items) |sid| {
                    if (try target.addRd(gpa, sid)) changed = true;
                }
            }
        }
        if (blk.terminator.kind == .abort) {
            if (target.addFx(.{ .panic = true })) changed = true;
        }
    }
    return changed;
}

fn collectOperandGlobalRead(gpa: std.mem.Allocator, op: nir.Operand, target: *FnSummary) !bool {
    var changed = false;
    const p: nir.Place = switch (op) {
        .constant => return false,
        .copy => |pl| pl,
        .move => |pl| pl,
    };
    if (p.root == .static_var) {
        if (try target.addRd(gpa, p.root.static_var)) changed = true;
    }
    for (p.projs) |proj| {
        if (proj == .index) {
            if (target.addFx(.{ .panic = true })) changed = true;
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

    // Recompute after the block fixpoint, since callee guarantees may change across SCC iterations.
    var required: std.ArrayList(types.StaticId) = .empty;
    defer required.deinit(gpa);
    var it = init_res.requires_init.iterator();
    while (it.next()) |si| try required.append(gpa, mod.statics.items[si].id);
    const changed = !std.mem.eql(types.StaticId, required.items, target.requires_init.items);
    if (changed) std.mem.swap(std.ArrayList(types.StaticId), &required, &target.requires_init);

    if (init_res.ret_init_is_top) {
        return changed; // remains TOP (non-terminating function vacuously satisfies must-init!)
    }

    var new_init: std.ArrayList(types.InitTarget) = .empty;
    defer new_init.deinit(gpa);

    // Collect initialized `&out` parameters and `late static`s
    for (0..f.param_count) |pi| {
        const l = f.getLocal(@fromBackingInt(@intCast(@as(u32, @intCast(pi)))));
        if (l.pass_mode == .out_view and init_res.ret_must_init.isSet(pi)) {
            try new_init.append(gpa, .{ .out_param = @intCast(pi) });
        }
    }
    for (mod.statics.items, 0..) |st, si| {
        if (st.is_late and init_res.ret_must_init.isSet(init_res.local_count + si)) {
            try new_init.append(gpa, .{ .late_static = st.id });
        }
    }

    // Check if target shrunk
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
    return changed;
}

/// Stage 6: Detect unique Box destructure (`box_unbox`) followed by `box_new` for static cell reuse (p. 2-3 & 15)!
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

/// Module interface (`.mti`) serialization & API lock support (design doc p. 2 & 12).
pub const LockedFnApi = struct {
    name: []const u8,
    summary: FnSummary,

    pub fn deinit(self: *LockedFnApi, gpa: std.mem.Allocator) void {
        gpa.free(self.name);
        self.summary.deinit(gpa);
    }
};

pub const emitInterfaceFile = @import("interface.zig").emitInterfaceFile;
