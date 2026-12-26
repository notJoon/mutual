const std = @import("std");
const base = @import("mutual_base");
const types = @import("mutual_types");
const nir = @import("mutual_nir");

const Csr = base.Csr;
const DenseBitMatrix = base.DenseBitMatrix;
const OriginSlot = types.OriginSlot;
const RetOrigin = types.RetOrigin;
const FlowPair = types.FlowPair;
const FnSummary = types.FnSummary;

pub const LoanId = u32;

/// Identifies a disjoint slice/element loan produced by a `from disjoint` primitive
/// (e.g. `split_at_mut`, `IterMut::next`).
/// Loans sharing `root_loan` with different `(point, comp)` are disjoint from each other,
/// while still conflicting with accesses to the parent place!
pub const DisjointTag = struct {
    root_loan: LoanId,
    point: nir.StmtPoint,
    comp: u16,
};

pub const LoanKind = union(enum) {
    /// Concrete loan `(place, shared/exclusive/out, creation_point)`
    concrete: struct {
        place: nir.Place,
        borrow_kind: nir.BorrowKind,
        creation_point: nir.StmtPoint,
        /// Non-null if this loan is a two-phase borrow reserved into this temp local
        two_phase_local: ?nir.NirLocalId = null,
    },
    /// Pseudo-loan `π(p)` or `π(*p)`
    pseudo: OriginSlot,
};

pub const Loan = struct {
    id: LoanId,
    parents: std.ArrayList(LoanId) = .empty,
    widened: bool = false,
    slot: ?OriginSlot = null,
    disjoint_tag: ?DisjointTag = null,
    kind: LoanKind,
};

pub const Ancestors = std.array_hash_map.Auto(LoanId, void);

/// The insertion order doubles as a worklist, so a diamond visits each loan once.
pub fn collectAncestors(gpa: std.mem.Allocator, loans: []const Loan, start: LoanId, seen: *Ancestors) !void {
    seen.clearRetainingCapacity();
    try seen.put(gpa, start, {});
    var i: usize = 0;
    while (i < seen.count()) : (i += 1) {
        for (loans[seen.keys()[i]].parents.items) |id| try seen.put(gpa, id, {});
    }
}

pub const OriginResult = struct {
    arena: std.heap.ArenaAllocator,
    loans: []Loan,
    /// OriginVar x Loan dense bit matrix `O[v]`
    origin_mat: DenseBitMatrix,
    /// Origin inclusion constraint graph as CSR
    constraint_csr: Csr(u32),
    /// Loan index per root local as CSR
    local_loan_csr: Csr(LoanId),
    /// Pseudo-loan IDs for parameters `p` and `*p`
    param_pseudo: []LoanId,
    param_deref_pseudo: []LoanId,
    /// Extracted return origins for summary `ret` (preserving tuple component indices!)
    inferred_ret: std.ArrayList(RetOrigin) = .empty,
    /// Extracted flow pairs for summary `flow`
    inferred_flow: std.ArrayList(FlowPair) = .empty,

    pub fn deinit(self: *OriginResult, gpa: std.mem.Allocator) void {
        self.arena.deinit();
        gpa.free(self.loans);
        self.origin_mat.deinit(gpa);
        self.constraint_csr.deinit(gpa);
        self.local_loan_csr.deinit(gpa);
        gpa.free(self.param_pseudo);
        gpa.free(self.param_deref_pseudo);
        for (self.inferred_ret.items) |r| r.deinit(gpa);
        self.inferred_ret.deinit(gpa);
        for (self.inferred_flow.items) |p| {
            p.from.deinit(gpa);
            p.to.deinit(gpa);
        }
        self.inferred_flow.deinit(gpa);
    }
};

/// Flow-Insensitive Origin Construction with per-component tuple origins and disjoint split tags.
pub fn analyzeOrigin(
    gpa: std.mem.Allocator,
    mod: *const nir.NirModule,
    f: *const nir.NirFn,
    summaries: []const FnSummary,
) !OriginResult {
    _ = mod;
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const alloc = arena.allocator();

    const Project = struct {
        src: u32,
        dest: u32,
        path: []const nir.Projection,
        point: nir.StmtPoint,
        kind: ?nir.BorrowKind = null,
        widened: bool = false,
        disjoint_comp: ?u16 = null,
    };
    var projects: std.ArrayList(Project) = .empty;
    defer projects.deinit(gpa);
    var loans: std.ArrayList(Loan) = .empty;
    errdefer loans.deinit(gpa);

    var local_loan_edges: std.ArrayList(Csr(LoanId).Edge) = .empty;
    defer local_loan_edges.deinit(gpa);

    // Constraint edges: `src -> dst` means `O[src] ⊆ O[dst]`
    var edges: std.ArrayList(Csr(u32).Edge) = .empty;
    defer edges.deinit(gpa);

    const Seed = struct { origin: u32, loan: LoanId };
    var seeds: std.ArrayList(Seed) = .empty;
    defer seeds.deinit(gpa);

    // Allocate pseudo-loans π(p) and π(*p) for all parameters
    const param_pseudo = try gpa.alloc(LoanId, f.param_count);
    errdefer gpa.free(param_pseudo);
    const param_deref_pseudo = try gpa.alloc(LoanId, f.param_count);
    errdefer gpa.free(param_deref_pseudo);

    for (0..f.param_count) |pi| {
        const lid_p: LoanId = @intCast(loans.items.len);
        try loans.append(gpa, .{ .id = lid_p, .kind = .{ .pseudo = .{ .param = @intCast(pi) } } });
        param_pseudo[pi] = lid_p;

        const lid_dp: LoanId = @intCast(loans.items.len);
        try loans.append(gpa, .{ .id = lid_dp, .kind = .{ .pseudo = .{ .content = @intCast(pi) } } });
        param_deref_pseudo[pi] = lid_dp;

        const l = f.getLocal(@fromBackingInt(@intCast(@as(u32, @intCast(pi)))));
        if (l.origin_var != .none) {
            try seeds.append(gpa, .{ .origin = @backingInt(l.origin_var), .loan = lid_p });
        }
        // Seed per-component origins for tuple-of-views parameters (`fn f(pair: (&u32, &u32))`)!
        for (l.component_origins) |co| {
            if (co != .none) {
                try seeds.append(gpa, .{ .origin = @backingInt(co), .loan = lid_p });
            }
        }
        if (l.content_origin_var != .none) {
            try seeds.append(gpa, .{ .origin = @backingInt(l.content_origin_var), .loan = lid_dp });
        }
    }

    const active_origin = try gpa.alloc(nir.OriginVarId, f.locals.len);
    defer gpa.free(active_origin);

    for (f.blocks) |blk| {
        // SSA overrides are block-local. At joins the canonical origin includes every incoming definition.
        for (f.locals, 0..) |l, i| active_origin[i] = l.origin_var;
        for (blk.stmts) |stmt| {
            switch (stmt.kind) {
                .assign => |a| {
                    const dest_o = resolveDestOrigin(f, a.dest, a.ssa_origin);
                    if (a.dest.root == .local and a.dest.projs.len == 0 and a.ssa_origin != .none) {
                        const dst_l = f.getLocal(a.dest.root.local);
                        if (dst_l.origin_var != .none and a.ssa_origin != dst_l.origin_var) {
                            try edges.append(gpa, .{ .from = @backingInt(a.ssa_origin), .to = @backingInt(dst_l.origin_var) });
                        }
                        active_origin[a.dest.root.local.index()] = a.ssa_origin;
                    }

                    switch (a.rvalue) {
                        .borrow => |br| {
                            const lid: LoanId = @intCast(loans.items.len);
                            const tp_local: ?nir.NirLocalId = if (br.two_phase and a.dest.root == .local) a.dest.root.local else null;
                            try loans.append(gpa, .{
                                .id = lid,
                                .kind = .{ .concrete = .{
                                    .place = br.place,
                                    .borrow_kind = br.kind,
                                    .creation_point = stmt.point,
                                    .two_phase_local = tp_local,
                                } },
                            });
                            if (dest_o != .none) {
                                try seeds.append(gpa, .{ .origin = @backingInt(dest_o), .loan = lid });
                            }
                            if (br.place.root == .local and br.place.projs.len == 0) {
                                try linkContent(gpa, &edges, f, a.dest, f.getLocal(br.place.root.local).origin_var);
                            }
                        },
                        .reborrow => |rb| {
                            if (rb.place.projs.len == 1) {
                                try linkContent(gpa, &edges, f, a.dest, f.getLocal(rb.source_view).content_origin_var);
                            }
                            const src = active_origin[rb.source_view.index()];
                            if (src != .none and dest_o != .none) try projects.append(gpa, .{
                                .src = @backingInt(src),
                                .dest = @backingInt(dest_o),
                                .path = rb.place.projs[1..],
                                .point = stmt.point,
                                .kind = rb.kind,
                            });
                        },
                        .use => |op| {
                            if (dest_o != .none) {
                                if (originOfOperand(f, active_origin, op)) |src_o| {
                                    try edges.append(gpa, .{ .from = @backingInt(src_o), .to = @backingInt(dest_o) });
                                }
                            }
                            // Propagate per-component tuple origins when copying/moving a tuple local or dereferencing `&(&u32, &u32)`
                            if (a.dest.root == .local and a.dest.projs.len == 0) {
                                const dst_l = f.getLocal(a.dest.root.local);
                                const src_place: ?nir.Place = switch (op) {
                                    .copy => |p| p,
                                    .move => |p| p,
                                    .constant => null,
                                };
                                var propagated_components = false;
                                if (src_place) |sp| {
                                    if (sp.root == .local and sp.projs.len == 0) {
                                        const src_l = f.getLocal(sp.root.local);
                                        const n = @min(dst_l.component_origins.len, src_l.component_origins.len);
                                        if (n > 0) {
                                            propagated_components = true;
                                            for (0..n) |ci| {
                                                if (src_l.component_origins[ci] != .none and dst_l.component_origins[ci] != .none) {
                                                    try edges.append(gpa, .{
                                                        .from = @backingInt(src_l.component_origins[ci]),
                                                        .to = @backingInt(dst_l.component_origins[ci]),
                                                    });
                                                }
                                            }
                                        }
                                        if (src_l.content_origin_var != .none) {
                                            try linkContent(gpa, &edges, f, a.dest, src_l.content_origin_var);
                                        }
                                    }
                                }
                                // Fallback: if `dst_l` is a tuple-of-views loaded from `*p` or another whole-origin source,
                                // propagate the source origin into every component so component origins are never erased!
                                if (!propagated_components and dst_l.component_origins.len > 0) {
                                    if (originOfOperand(f, active_origin, op)) |src_o| {
                                        for (dst_l.component_origins) |co| {
                                            if (co != .none) {
                                                try edges.append(gpa, .{ .from = @backingInt(src_o), .to = @backingInt(co) });
                                            }
                                        }
                                    }
                                }
                            }
                            // `*m = w` (m is `&mut` to view-kind) -> `O[w] ⊆ content(m)`
                            if (a.dest.root == .local and a.dest.projs.len > 0 and a.dest.projs[0] == .deref) {
                                const ml = f.getLocal(a.dest.root.local);
                                if (ml.content_origin_var != .none) {
                                    if (originOfOperand(f, active_origin, op)) |src_o| {
                                        try edges.append(gpa, .{ .from = @backingInt(src_o), .to = @backingInt(ml.content_origin_var) });
                                    }
                                }
                            }
                        },
                        .aggregate => |ag| {
                            const dst_comps: []const nir.OriginVarId = if (a.dest.root == .local and a.dest.projs.len == 0)
                                f.getLocal(a.dest.root.local).component_origins
                            else
                                &.{};
                            for (ag.fields, 0..) |fld, fi| {
                                if (originOfOperand(f, active_origin, fld)) |fo| {
                                    if (dest_o != .none) {
                                        try edges.append(gpa, .{ .from = @backingInt(fo), .to = @backingInt(dest_o) });
                                    }
                                    if (fi < dst_comps.len and dst_comps[fi] != .none) {
                                        try edges.append(gpa, .{ .from = @backingInt(fo), .to = @backingInt(dst_comps[fi]) });
                                    }
                                }
                            }
                        },
                        else => {},
                    }
                },
                .call => |c| {
                    const dest_o = resolveDestOrigin(f, c.dest, c.dest_origin);
                    const dst_comps: []const nir.OriginVarId = if (c.dest.root == .local and c.dest.projs.len == 0)
                        f.getLocal(c.dest.root.local).component_origins
                    else
                        &.{};
                    if (c.callee == .direct) {
                        const callee_sum = &summaries[c.callee.direct.index()];
                        if (dest_o != .none) {
                            for (callee_sum.ret.items) |ret_entry| {
                                const slot = ret_entry.slot;
                                if (ret_entry.disjoint and dst_comps.len > 0 and ret_entry.component == null) {
                                    // Disjoint split into tuple components (e.g. `split_at_mut` -> `(&mut [t], &mut [t])`)
                                    for (dst_comps, 0..) |comp_o, ci| {
                                        if (comp_o == .none) continue;
                                        try emitRetOriginFlow(gpa, alloc, f, active_origin, c.args, slot, comp_o, stmt.point, @intCast(ci), &edges, &projects);
                                        try edges.append(gpa, .{ .from = @backingInt(comp_o), .to = @backingInt(dest_o) });
                                    }
                                } else if (ret_entry.component == null and dst_comps.len > 0) {
                                    // Whole-tuple return from `pub fn` / `extern fn` without per-component entries:
                                    // populate EVERY tuple component conservatively so destructuring never loses loans!
                                    try emitRetOriginFlow(gpa, alloc, f, active_origin, c.args, slot, dest_o, stmt.point, null, &edges, &projects);
                                    for (dst_comps) |comp_o| {
                                        if (comp_o != .none) {
                                            try edges.append(gpa, .{ .from = @backingInt(dest_o), .to = @backingInt(comp_o) });
                                        }
                                    }
                                } else {
                                    const target_o: nir.OriginVarId = if (ret_entry.component) |ci|
                                        (if (ci < dst_comps.len and dst_comps[ci] != .none) dst_comps[ci] else dest_o)
                                    else
                                        dest_o;
                                    const disj_comp: ?u16 = if (ret_entry.disjoint) (ret_entry.component orelse 0) else null;
                                    try emitRetOriginFlow(gpa, alloc, f, active_origin, c.args, slot, target_o, stmt.point, disj_comp, &edges, &projects);
                                    if (target_o != dest_o) {
                                        try edges.append(gpa, .{ .from = @backingInt(target_o), .to = @backingInt(dest_o) });
                                    }
                                }
                            }
                        }
                        for (callee_sum.flow.items) |pair| {
                            const from_o = originOfArgSlot(f, active_origin, c.args, pair.from);
                            const to_o = contentOriginOfArgSlot(f, c.args, pair.to);
                            if (from_o != null and to_o != null) {
                                try edges.append(gpa, .{ .from = @backingInt(from_o.?), .to = @backingInt(to_o.?) });
                            }
                        }
                    } else if (c.callee == .indirect_param or c.callee == .indirect_local) {
                        // Conservative upper bound for unknown indirect calls (`fn`, `dyn`, closures):
                        // 1. All view args may flow to return (and every tuple component of return).
                        if (dest_o != .none) {
                            for (c.args) |arg| {
                                if (originOfOperand(f, active_origin, arg)) |ao| {
                                    try edges.append(gpa, .{ .from = @backingInt(ao), .to = @backingInt(dest_o) });
                                    for (dst_comps) |comp_o| {
                                        if (comp_o != .none) {
                                            try edges.append(gpa, .{ .from = @backingInt(ao), .to = @backingInt(comp_o) });
                                        }
                                    }
                                }
                            }
                        }
                        // 2. All view args may flow into the content of any `&mut V` argument!
                        for (c.args, 0..) |dst_arg, di| {
                            const dst_place: ?nir.Place = switch (dst_arg) {
                                .copy => |p| p,
                                .move => |p| p,
                                .constant => null,
                            };
                            const dp = dst_place orelse continue;
                            if (dp.root != .local) continue;
                            const dst_content = f.getLocal(dp.root.local).content_origin_var;
                            if (dst_content == .none) continue;
                            for (c.args, 0..) |src_arg, si| {
                                if (si == di) continue;
                                if (originOfOperand(f, active_origin, src_arg)) |ao| {
                                    try edges.append(gpa, .{ .from = @backingInt(ao), .to = @backingInt(dst_content) });
                                }
                            }
                        }
                    }
                },
                else => {},
            }
        }
        // Tail call returning a view
        if (blk.terminator.kind == .tail_call and f.ret_is_view) {
            const tc = blk.terminator.kind.tail_call;
            const ret_o: nir.OriginVarId = @fromBackingInt(f.origin_var_count);
            if (tc.callee == .direct) {
                for (summaries[tc.callee.direct.index()].ret.items) |ret_entry| {
                    try emitRetOriginFlow(gpa, alloc, f, active_origin, tc.args, ret_entry.slot, ret_o, blk.terminator.point, if (ret_entry.disjoint) @as(?u16, 0) else null, &edges, &projects);
                }
            }
        }
    }

    const origin_count = f.origin_var_count + @as(u32, @intFromBool(f.ret_is_view));
    var constraint_csr = try Csr(u32).buildFromEdges(gpa, origin_count, edges.items);
    errdefer constraint_csr.deinit(gpa);

    var scc = try base.tarjanScc(gpa, constraint_csr);
    defer scc.deinit(gpa);

    const PointKey = struct { point: nir.StmtPoint, comp: u16, is_disjoint: bool };
    var by_point: std.AutoHashMapUnmanaged(PointKey, std.ArrayList(LoanId)) = .empty;
    var ancestors: Ancestors = .empty;
    defer ancestors.deinit(gpa);
    var first: usize = 0;
    var origin_mat: DenseBitMatrix = undefined;
    while (true) {
        const end = loans.items.len;
        origin_mat = try DenseBitMatrix.initEmpty(gpa, origin_count, end);
        errdefer origin_mat.deinit(gpa);
        for (seeds.items) |sd| origin_mat.set(sd.origin, sd.loan);

        var c_idx = scc.compCount();
        while (c_idx > 0) {
            c_idx -= 1;
            const members = scc.components.slice(c_idx);
            const rep = members[0];
            for (members[1..]) |m| _ = origin_mat.orRow(rep, m);
            for (members[1..]) |m| _ = origin_mat.orRow(m, rep);
            for (members) |u| {
                for (constraint_csr.slice(u)) |v| {
                    if (scc.comp_of[v] != c_idx) {
                        _ = origin_mat.orRow(v, u);
                    }
                }
            }
        }

        var next_first = end;
        for (projects.items) |pr| {
            var it = origin_mat.row(pr.src).iterator();
            parents: while (it.next()) |lid| {
                if (lid < first) continue;
                const parent = loans.items[lid];
                const pkey: PointKey = .{
                    .point = pr.point,
                    .comp = pr.disjoint_comp orelse 0,
                    .is_disjoint = pr.disjoint_comp != null,
                };
                const entry = try by_point.getOrPut(alloc, pkey);
                if (!entry.found_existing) entry.value_ptr.* = .empty;
                const at_point = entry.value_ptr;
                if (at_point.items.len != 0) {
                    try collectAncestors(gpa, loans.items, parent.id, &ancestors);
                    for (at_point.items) |id| if (ancestors.contains(id)) continue :parents;
                }
                const place = try projectPlace(alloc, parent, if (parent.widened) &.{} else pr.path);
                const kind = pr.kind orelse switch (parent.kind) {
                    .concrete => |c| c.borrow_kind,
                    .pseudo => if (place.root == .local and f.getLocal(place.root.local).pass_mode == .mut_view) nir.BorrowKind.exclusive else .shared,
                };
                const widened = parent.widened or pr.widened;
                // Preserve the root loan across nested disjoint splits (`split(split(s).0)`)!
                const disjoint_tag: ?DisjointTag = if (pr.disjoint_comp) |dc| .{
                    .root_loan = if (parent.disjoint_tag) |pt| pt.root_loan else parent.id,
                    .point = pr.point,
                    .comp = dc,
                } else parent.disjoint_tag;
                for (at_point.items) |id| {
                    const loan = &loans.items[id];
                    const c = loan.kind.concrete;
                    if (c.borrow_kind != kind or !c.place.eql(place)) continue;
                    if (std.mem.indexOfScalar(LoanId, loan.parents.items, parent.id) == null)
                        try loan.parents.append(alloc, parent.id);
                    if (widened and !loan.widened) {
                        loan.widened = true;
                        next_first = @min(next_first, id);
                    }
                    continue :parents;
                }
                const id: LoanId = @intCast(loans.items.len);
                try at_point.append(alloc, id);
                try loans.append(gpa, .{
                    .id = id,
                    .widened = widened,
                    .disjoint_tag = disjoint_tag,
                    .kind = .{ .concrete = .{
                        .place = place,
                        .creation_point = pr.point,
                        .borrow_kind = kind,
                    } },
                });
                try loans.items[id].parents.append(alloc, parent.id);
                try seeds.append(gpa, .{ .origin = pr.dest, .loan = id });
            }
        }
        if (loans.items.len == next_first) break;
        first = next_first;
        origin_mat.deinit(gpa);
    }
    errdefer origin_mat.deinit(gpa);

    for (loans.items) |*loan| {
        loan.slot = try slotOfLoan(alloc, f, loan.*);
        if (loan.kind != .concrete) continue;
        switch (loan.kind.concrete.place.root) {
            .local => |rl| try local_loan_edges.append(gpa, .{ .from = @backingInt(rl), .to = loan.id }),
            .static_var => {},
        }
    }
    var local_loan_csr = try Csr(LoanId).buildFromEdges(gpa, f.locals.len, local_loan_edges.items);
    errdefer local_loan_csr.deinit(gpa);

    var inferred_ret: std.ArrayList(RetOrigin) = .empty;
    errdefer {
        for (inferred_ret.items) |r| r.deinit(gpa);
        inferred_ret.deinit(gpa);
    }
    var inferred_flow: std.ArrayList(FlowPair) = .empty;
    errdefer {
        for (inferred_flow.items) |p| {
            p.from.deinit(gpa);
            p.to.deinit(gpa);
        }
        inferred_flow.deinit(gpa);
    }

    for (f.blocks) |blk| {
        if (!f.ret_is_view) continue;
        // Check if returning a tuple with per-component origins
        if (blk.terminator.kind == .return_val) {
            if (blk.terminator.kind.return_val) |rv| {
                const ret_place: ?nir.Place = switch (rv) {
                    .copy => |p| p,
                    .move => |p| p,
                    .constant => null,
                };
                if (ret_place) |rp| {
                    if (rp.root == .local and rp.projs.len == 0) {
                        const rl = f.getLocal(rp.root.local);
                        if (rl.component_origins.len > 0) {
                            for (rl.component_origins, 0..) |co, ci| {
                                if (co == .none) continue;
                                var it = origin_mat.row(co.index()).iterator();
                                while (it.next()) |lid| {
                                    if (loans.items[lid].slot) |slot| {
                                        try appendUniqueRet(gpa, &inferred_ret, .{
                                            .slot = slot,
                                            .component = @intCast(ci),
                                            .disjoint = loans.items[lid].disjoint_tag != null,
                                        });
                                    }
                                }
                            }
                            continue;
                        }
                    }
                }
            }
        }
        const ro = returnOrigin(f, blk.terminator) orelse continue;
        var it = origin_mat.row(ro.index()).iterator();
        while (it.next()) |lid| {
            if (loans.items[lid].slot) |slot| {
                try appendUniqueRet(gpa, &inferred_ret, .{
                    .slot = slot,
                    .disjoint = loans.items[lid].disjoint_tag != null,
                });
            }
        }
    }

    for (0..f.param_count) |pi| {
        const pl = f.getLocal(@fromBackingInt(@intCast(@as(u32, @intCast(pi)))));
        if (pl.content_origin_var == .none) continue;
        const self_content = OriginSlot{ .content = @intCast(pi) };
        var it = origin_mat.row(pl.content_origin_var.index()).iterator();
        while (it.next()) |lid| {
            if (loans.items[lid].slot) |from_slot| {
                if (lid != param_deref_pseudo[pi]) {
                    const pair = FlowPair{ .from = from_slot, .to = self_content };
                    try appendUniqueFlow(gpa, &inferred_flow, pair);
                }
            }
        }
    }

    return .{
        .arena = arena,
        .loans = try loans.toOwnedSlice(gpa),
        .origin_mat = origin_mat,
        .constraint_csr = constraint_csr,
        .local_loan_csr = local_loan_csr,
        .param_pseudo = param_pseudo,
        .param_deref_pseudo = param_deref_pseudo,
        .inferred_ret = inferred_ret,
        .inferred_flow = inferred_flow,
    };
}

fn emitRetOriginFlow(
    gpa: std.mem.Allocator,
    alloc: std.mem.Allocator,
    f: *const nir.NirFn,
    active_origin: []const nir.OriginVarId,
    args: []const nir.Operand,
    slot: OriginSlot,
    dest_o: nir.OriginVarId,
    point: nir.StmtPoint,
    disjoint_comp: ?u16,
    edges: *std.ArrayList(Csr(u32).Edge),
    projects: anytype,
) !void {
    if (slot == .param_deref) {
        const d = slot.param_deref;
        if (d.param >= args.len) return;
        const src = originOfOperand(f, active_origin, args[d.param]) orelse return;
        const path = try alloc.alloc(nir.Projection, d.fields.len);
        for (path, d.fields) |*proj, field| proj.* = .{ .field = field };
        try projects.append(gpa, .{
            .src = @backingInt(src),
            .dest = @backingInt(dest_o),
            .path = path,
            .point = point,
            .widened = d.widened,
            .disjoint_comp = disjoint_comp,
        });
    } else if (originOfArgSlot(f, active_origin, args, slot)) |ao| {
        if (disjoint_comp != null) {
            try projects.append(gpa, .{
                .src = @backingInt(ao),
                .dest = @backingInt(dest_o),
                .path = &.{},
                .point = point,
                .disjoint_comp = disjoint_comp,
            });
        } else {
            try edges.append(gpa, .{ .from = @backingInt(ao), .to = @backingInt(dest_o) });
        }
    }
}

fn linkContent(gpa: std.mem.Allocator, edges: *std.ArrayList(Csr(u32).Edge), f: *const nir.NirFn, dest: nir.Place, src: nir.OriginVarId) !void {
    if (src == .none or dest.root != .local or dest.projs.len != 0) return;
    const content = f.getLocal(dest.root.local).content_origin_var;
    if (content == .none) return;
    try edges.append(gpa, .{ .from = @backingInt(src), .to = @backingInt(content) });
    try edges.append(gpa, .{ .from = @backingInt(content), .to = @backingInt(src) });
}

pub fn returnOrigin(f: *const nir.NirFn, term: nir.Terminator) ?nir.OriginVarId {
    if (!f.ret_is_view) return null;
    return switch (term.kind) {
        .return_val => |rv| originOfOperand(f, null, rv orelse return null),
        .tail_call => @fromBackingInt(f.origin_var_count),
        else => null,
    };
}

fn resolveDestOrigin(f: *const nir.NirFn, dest: nir.Place, ssa_origin: nir.OriginVarId) nir.OriginVarId {
    if (ssa_origin != .none) return ssa_origin;
    if (dest.root == .local and dest.projs.len == 0) {
        return f.getLocal(dest.root.local).origin_var;
    }
    return .none;
}

pub fn originOfOperand(f: *const nir.NirFn, active_origin: ?[]const nir.OriginVarId, op: nir.Operand) ?nir.OriginVarId {
    const place = switch (op) {
        .constant => return null,
        .copy => |p| p,
        .move => |p| p,
    };
    if (place.root != .local) return null;
    const lid = place.root.local;
    const l = f.getLocal(lid);
    // Tuple field projection yields per-component origin!
    if (place.projs.len == 1 and place.projs[0] == .field) {
        const fi = place.projs[0].field;
        if (fi < l.component_origins.len and l.component_origins[fi] != .none) {
            return l.component_origins[fi];
        }
    }
    // Reading `*m` where m has a content_origin_var yields `content(m)`
    if (place.projs.len > 0 and place.projs[0] == .deref and l.content_origin_var != .none) {
        return l.content_origin_var;
    }
    if (active_origin) |ao| {
        if (ao[lid.index()] != .none) return ao[lid.index()];
    }
    if (l.origin_var != .none) return l.origin_var;
    return null;
}

fn originOfArgSlot(f: *const nir.NirFn, active_origin: []const nir.OriginVarId, args: []const nir.Operand, slot: OriginSlot) ?nir.OriginVarId {
    return switch (slot) {
        .param => |pi| if (pi < args.len) originOfOperand(f, active_origin, args[pi]) else null,
        .content => contentOriginOfArgSlot(f, args, slot),
        .param_deref => |d| if (d.param < args.len) originOfOperand(f, active_origin, args[d.param]) else null,
    };
}

fn contentOriginOfArgSlot(f: *const nir.NirFn, args: []const nir.Operand, slot: OriginSlot) ?nir.OriginVarId {
    const pi: u16 = switch (slot) {
        .param, .content => |i| i,
        .param_deref => |d| d.param,
    };
    if (pi >= args.len) return null;
    const p: nir.Place = switch (args[pi]) {
        .copy => |pl| pl,
        .move => |pl| pl,
        .constant => return null,
    };
    if (p.root == .local) {
        const l = f.getLocal(p.root.local);
        if (l.content_origin_var != .none) return l.content_origin_var;
    }
    return null;
}

pub fn projectPlace(alloc: std.mem.Allocator, loan: Loan, path: []const nir.Projection) !nir.Place {
    var place: nir.Place = switch (loan.kind) {
        .concrete => |c| c.place,
        .pseudo => |s| switch (s) {
            .param => |i| .{ .root = .{ .local = @fromBackingInt(i) }, .projs = &.{.deref} },
            .content => |i| .{ .root = .{ .local = @fromBackingInt(i) }, .projs = &.{ .deref, .deref } },
            .param_deref => unreachable,
        },
    };
    if (path.len != 0) place.projs = try std.mem.concat(alloc, nir.Projection, &.{ place.projs, path });
    return place;
}

/// Maps a loan to its OriginSlot if it is valid to escape via return / flow.
/// Returns `null` if the loan borrows a local stack variable (dangling!).
/// Soundness rule (v0.1.0): an exclusive reborrow through `&mut V` (`&mut **b` / `&mut *b.r`)
/// locks `b` (`param_deref`) rather than collapsing to `content(b)`, preventing safe `&mut` aliasing!
pub fn slotOfLoan(alloc: std.mem.Allocator, f: *const nir.NirFn, loan: Loan) !?OriginSlot {
    return switch (loan.kind) {
        .pseudo => |s| s,
        .concrete => |c| switch (c.place.root) {
            .static_var => null,
            .local => |lid| blk: {
                const l = f.getLocal(lid);
                if (!l.is_param or !l.is_view or c.place.projs.len == 0) break :blk null;
                if (c.place.projs[0] != .deref) break :blk .{ .param = l.param_index };
                const suffix = c.place.projs[1..];
                if (suffix.len > 0 and suffix[0] == .deref and l.content_origin_var != .none and c.borrow_kind == .shared)
                    break :blk .{ .content = l.param_index };
                var n: usize = 0;
                while (n < suffix.len and suffix[n] == .field) n += 1;
                const fields = try alloc.alloc(u16, n);
                for (fields, suffix[0..n]) |*field, proj| field.* = proj.field;
                var slot = OriginSlot.pointee(l.param_index, fields);
                slot.param_deref.widened = loan.widened or n < suffix.len;
                break :blk slot;
            },
        },
    };
}

fn appendUniqueRet(gpa: std.mem.Allocator, list: *std.ArrayList(RetOrigin), entry: RetOrigin) !void {
    for (list.items) |r| if (r.eql(entry)) return;
    try list.append(gpa, try entry.owned(gpa));
}

fn appendUniqueFlow(gpa: std.mem.Allocator, list: *std.ArrayList(FlowPair), pair: FlowPair) !void {
    for (list.items) |p| if (p.eql(pair)) return;
    const from = try pair.from.owned(gpa);
    errdefer from.deinit(gpa);
    try list.append(gpa, .{ .from = from, .to = try pair.to.owned(gpa) });
}

test "substitute a returned field through a parameter reborrow" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const header = try projectPlace(arena.allocator(), .{ .id = 0, .kind = .{ .pseudo = .{ .param = 1 } } }, &.{.{ .field = 2 }});
    const title = try projectPlace(arena.allocator(), .{ .id = 1, .kind = .{ .concrete = .{ .place = header, .borrow_kind = .shared, .creation_point = 1 } } }, &.{.{ .field = 3 }});
    try std.testing.expect(title.eql(.{ .root = .{ .local = @fromBackingInt(@intCast(1)) }, .projs = &.{ .deref, .{ .field = 2 }, .{ .field = 3 } } }));
}
