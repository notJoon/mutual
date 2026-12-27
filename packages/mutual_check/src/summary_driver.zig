const std = @import("std");
const builtin = @import("builtin");
const base = @import("mutual_base");
const types = @import("mutual_types");
const nir = @import("mutual_nir");
const init_mod = @import("init.zig");
const origin_mod = @import("origin.zig");
const liveness_mod = @import("liveness.zig");
const conflict_mod = @import("conflict.zig");

const FnSummary = types.FnSummary;
const OriginSlot = types.OriginSlot;

pub const CellReuseSite = struct { fn_id: types.FnId, unbox_point: nir.StmtPoint, box_new_point: nir.StmtPoint, reused_local: nir.NirLocalId };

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

/// The contract callers assume for a function whose body they do not look into (`pub` or bodyless).
/// Default `flow`: any view argument, and what it reaches, may be stored into the contents of any *other*
/// argument that can be written through (`&mut`/`&out` of a view-kind type, or a by-value view such as a closure).
/// A function never stores loans on an argument into that same argument; `checkPublicContract` holds bodies to this.
fn initDeclaredContractSummary(gpa: std.mem.Allocator, mod: *const nir.NirModule, f: *const nir.NirFn, sum: *FnSummary) !void {
    if (f.declared_bounds.has_from_clause) {
        for (f.declared_bounds.from_slots) |e| _ = try sum.addRetOrigin(gpa, e);
    } else if (f.ret_is_view) for (0..f.param_count) |pi| {
        const pl = f.param(pi);
        if (!pl.is_view) continue;
        _ = try sum.addRet(gpa, .{ .param = @intCast(pi) });
        if (origin_mod.hasContent(mod, pl)) _ = try sum.addRet(gpa, .{ .content = @intCast(pi) });
        if (pl.pass_mode != .owned) _ = try sum.addRet(gpa, OriginSlot.pointee(@intCast(pi), &.{}));
    };
    for (0..f.param_count) |di| {
        const dst = f.param(di);
        if (!origin_mod.hasContent(mod, dst) or (dst.pass_mode != .mut_view and dst.pass_mode != .out_view and dst.content_origin_var != .none)) continue;
        const dst_slot = OriginSlot{ .content = @intCast(di) };
        for (0..f.param_count) |si| if (si != di and f.param(si).is_view) {
            _ = try sum.addFlow(gpa, .{ .from = .{ .param = @intCast(si) }, .to = dst_slot });
            if (origin_mod.hasContent(mod, f.param(si))) _ = try sum.addFlow(gpa, .{ .from = .{ .content = @intCast(si) }, .to = dst_slot });
        };
    }
}

/// Public functions and instances expose only declared origins. Explicit `from` and
/// definite `&out` initialization are checked at each return, including tail calls.
fn checkPublicContract(gpa: std.mem.Allocator, f: *const nir.NirFn, sum: *const FnSummary, res: *const origin_mod.OriginResult, diags: *base.DiagnosticBag) !void {
    if (!f.declared_bounds.has_from_clause) for (res.inferred_ret.items) |origin| {
        for (sum.ret.items) |d| if (d.slot.contains(origin.slot)) break else {} else return diags.addError(gpa, .origin_bound_violation, f.span, "returned view exceeds the signature's origin bound", .{});
    };
    for (res.inferred_flow.items) |p| {
        if (p.from == .content and p.from.content == p.to.content) continue;
        for (sum.flow.items) |d| if (d.to.eql(p.to) and d.from.contains(p.from)) break else {} else return diags.addError(gpa, .origin_bound_violation, f.span, "function stores a view into a parameter's contents that its signature does not allow", .{});
    }
}

pub fn checkModule(gpa: std.mem.Allocator, mod: *const nir.NirModule, interner: *const base.Interner, diags: *base.DiagnosticBag) !CheckedNirModule {
    const fc = mod.fns.items.len;
    const summaries = try gpa.alloc(FnSummary, fc);
    errdefer {
        for (summaries) |*s| s.deinit(gpa);
        gpa.free(summaries);
    }
    for (mod.fns.items, 0..) |*f, i| {
        summaries[i] = .{ .is_pub = f.is_pub, .declared = f.declared_bounds };
        if (!f.has_body or f.is_pub) try initDeclaredContractSummary(gpa, mod, f, &summaries[i]);
    }

    var scc = try base.tarjanScc(gpa, mod.call_graph_csr);
    defer scc.deinit(gpa);
    for (0..scc.compCount()) |cid| {
        const members = scc.components.slice(cid);
        for (0..64) |_| {
            var changed = false;
            for (members) |fi| if (mod.fns.items[fi].has_body and try updateMaySummary(gpa, mod, &mod.fns.items[fi], summaries, &summaries[fi])) {
                changed = true;
            };
            if (!changed) break;
        }
        for (members) |fi| {
            const f = &mod.fns.items[fi];
            if (f.has_body) {
                summaries[fi].init_is_top = true;
                summaries[fi].init.clearRetainingCapacity();
            } else for (0..f.param_count) |pi| {
                if (f.param(pi).pass_mode == .out_view) _ = try summaries[fi].addInit(gpa, .{ .out_param = @intCast(pi) });
            }
        }
        for (0..64) |_| {
            var changed = false;
            for (members) |fi| if (mod.fns.items[fi].has_body and try updateMustSummary(gpa, mod, &mod.fns.items[fi], summaries, interner, &summaries[fi])) {
                changed = true;
            };
            if (!changed) break;
        }
        if (builtin.mode == .debug) for (members) |fi| if (mod.fns.items[fi].has_body) {
            var clone_sum = try summaries[fi].clone(gpa);
            defer clone_sum.deinit(gpa);
            std.debug.assert(!try updateMaySummary(gpa, mod, &mod.fns.items[fi], summaries, &clone_sum));
        };
    }

    const drop_plans = try gpa.alloc([]init_mod.DropDecision, fc);
    errdefer {
        for (drop_plans) |dp| gpa.free(dp);
        gpa.free(drop_plans);
    }
    @memset(drop_plans, &.{});
    var reuses: std.ArrayList(CellReuseSite) = .empty;
    errdefer reuses.deinit(gpa);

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
        // Rule 37 also covers writes through aliases and helper calls.
        if (f.is_closure_body and f.env != .none) for (origin_res.inferred_flow.items) |flow| {
            if (flow.to != .content or flow.to.content != 0 or flow.from.eql(flow.to)) continue;
            try diags.addError(gpa, .closure_capture_error, f.span, "a closure cannot store a view into its captures (rule 37)", .{});
            break;
        };
        if (f.is_pub) try checkPublicContract(gpa, f, &summaries[fi], &origin_res, diags);
        var avail: ?struct { pt: nir.StmtPoint, local: nir.NirLocalId } = null;
        for (f.blocks) |blk| for (blk.stmts) |st| switch (st.kind) {
            .box_unbox => |bu| avail = .{ .pt = st.point, .local = bu.src },
            .assign => |a| if (a.rvalue == .box_new) if (avail) |ub| {
                try reuses.append(gpa, .{ .fn_id = f.id, .unbox_point = ub.pt, .box_new_point = st.point, .reused_local = ub.local });
                avail = null;
            },
            else => {},
        };
    }
    return .{ .nir_mod = mod, .summaries = summaries, .drop_plans = drop_plans, .cell_reuses = try reuses.toOwnedSlice(gpa) };
}

fn updateMaySummary(gpa: std.mem.Allocator, mod: *const nir.NirModule, f: *const nir.NirFn, all: []const FnSummary, target: *FnSummary) !bool {
    if (f.is_pub) return false;
    var res = try origin_mod.analyzeOrigin(gpa, mod, f, all);
    defer res.deinit(gpa);
    var changed = false;
    for (res.inferred_ret.items) |e| if (try target.addRetOrigin(gpa, e)) {
        changed = true;
    };
    for (res.inferred_flow.items) |p| if (try target.addFlow(gpa, p)) {
        changed = true;
    };
    return changed;
}

fn updateMustSummary(gpa: std.mem.Allocator, mod: *const nir.NirModule, f: *const nir.NirFn, all: []const FnSummary, interner: *const base.Interner, target: *FnSummary) !bool {
    var res = try init_mod.analyzeInit(gpa, mod, f, all, interner, null);
    defer res.deinit(gpa);
    if (res.ret_init_is_top) return false;
    var next: std.ArrayList(types.InitTarget) = .empty;
    defer next.deinit(gpa);
    for (0..f.param_count) |pi| if (f.param(pi).pass_mode == .out_view and res.ret_must_init.isSet(pi)) try next.append(gpa, .{ .out_param = @intCast(pi) });
    const same = !target.init_is_top and target.init.items.len == next.items.len and blk: {
        for (target.init.items) |o| {
            for (next.items) |n| if (o.eql(n)) break else {} else break :blk false;
        }
        break :blk true;
    };
    if (same) return false;
    target.init_is_top = false;
    target.init.clearRetainingCapacity();
    try target.init.appendSlice(gpa, next.items);
    return true;
}
