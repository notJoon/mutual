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
pub const DisjointTag = struct { root_loan: LoanId, point: nir.StmtPoint, comp: u16 };
pub const LoanKind = union(enum) {
    concrete: struct { place: nir.Place, borrow_kind: nir.BorrowKind, creation_point: nir.StmtPoint, two_phase_local: ?nir.NirLocalId = null },
    pseudo: OriginSlot,
};
pub const Loan = struct { id: LoanId, parents: std.ArrayList(LoanId) = .empty, widened: bool = false, slot: ?OriginSlot = null, disjoint_tag: ?DisjointTag = null, kind: LoanKind };
pub const Ancestors = std.array_hash_map.Auto(LoanId, void);

pub fn collectAncestors(gpa: std.mem.Allocator, loans: []const Loan, start: LoanId, seen: *Ancestors) !void {
    seen.clearRetainingCapacity();
    try seen.put(gpa, start, {});
    var i: usize = 0;
    while (i < seen.count()) : (i += 1) for (loans[seen.keys()[i]].parents.items) |id| try seen.put(gpa, id, {});
}

pub const OriginResult = struct {
    arena: std.heap.ArenaAllocator,
    loans: []Loan,
    origin_mat: DenseBitMatrix,
    constraint_csr: Csr(u32),
    local_loan_csr: Csr(LoanId),
    param_pseudo: []LoanId,
    param_deref_pseudo: []LoanId,
    inferred_ret: std.ArrayList(RetOrigin) = .empty,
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

fn addEdge(gpa: std.mem.Allocator, edges: *std.ArrayList(Csr(u32).Edge), from: nir.OriginVarId, to: nir.OriginVarId) !void {
    if (from != .none and to != .none) try edges.append(gpa, .{ .from = @backingInt(from), .to = @backingInt(to) });
}

fn destComps(f: *const nir.NirFn, p: nir.Place) []const nir.OriginVarId {
    return if (p.root == .local and p.projs.len == 0) f.getLocal(p.root.local).component_origins else &.{};
}

pub fn analyzeOrigin(gpa: std.mem.Allocator, mod: *const nir.NirModule, f: *const nir.NirFn, summaries: []const FnSummary) !OriginResult {
    _ = mod;
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const alloc = arena.allocator();

    const Project = struct { src: u32, dest: u32, path: []const nir.Projection, point: nir.StmtPoint, kind: ?nir.BorrowKind = null, widened: bool = false, disjoint_comp: ?u16 = null };
    var projects: std.ArrayList(Project) = .empty;
    defer projects.deinit(gpa);
    var loans: std.ArrayList(Loan) = .empty;
    errdefer loans.deinit(gpa);
    var local_loan_edges: std.ArrayList(Csr(LoanId).Edge) = .empty;
    defer local_loan_edges.deinit(gpa);
    var edges: std.ArrayList(Csr(u32).Edge) = .empty;
    defer edges.deinit(gpa);
    var seeds: std.ArrayList(struct { origin: u32, loan: LoanId }) = .empty;
    defer seeds.deinit(gpa);

    const param_pseudo = try gpa.alloc(LoanId, f.param_count);
    errdefer gpa.free(param_pseudo);
    const param_deref_pseudo = try gpa.alloc(LoanId, f.param_count);
    errdefer gpa.free(param_deref_pseudo);

    for (0..f.param_count) |pi| {
        const lp: LoanId = @intCast(loans.items.len);
        try loans.append(gpa, .{ .id = lp, .kind = .{ .pseudo = .{ .param = @intCast(pi) } } });
        param_pseudo[pi] = lp;
        const ldp: LoanId = @intCast(loans.items.len);
        try loans.append(gpa, .{ .id = ldp, .kind = .{ .pseudo = .{ .content = @intCast(pi) } } });
        param_deref_pseudo[pi] = ldp;
        const l = f.param(pi);
        if (l.origin_var != .none) try seeds.append(gpa, .{ .origin = @backingInt(l.origin_var), .loan = lp });
        for (l.component_origins) |co| if (co != .none) try seeds.append(gpa, .{ .origin = @backingInt(co), .loan = lp });
        if (l.content_origin_var != .none) try seeds.append(gpa, .{ .origin = @backingInt(l.content_origin_var), .loan = ldp });
    }

    const active = try gpa.alloc(nir.OriginVarId, f.locals.len);
    defer gpa.free(active);
    for (f.blocks) |blk| {
        for (f.locals, 0..) |l, i| active[i] = l.origin_var;
        for (blk.stmts) |stmt| switch (stmt.kind) {
            .assign => |a| {
                const dest_o = resolveDestOrigin(f, a.dest, a.ssa_origin);
                if (a.dest.root == .local and a.dest.projs.len == 0 and a.ssa_origin != .none) {
                    const dl = f.getLocal(a.dest.root.local);
                    if (a.ssa_origin != dl.origin_var) try addEdge(gpa, &edges, a.ssa_origin, dl.origin_var);
                    active[a.dest.root.local.index()] = a.ssa_origin;
                }
                switch (a.rvalue) {
                    .borrow => |br| {
                        const lid: LoanId = @intCast(loans.items.len);
                        try loans.append(gpa, .{ .id = lid, .kind = .{ .concrete = .{ .place = br.place, .borrow_kind = br.kind, .creation_point = stmt.point, .two_phase_local = if (br.two_phase and a.dest.root == .local) a.dest.root.local else null } } });
                        if (dest_o != .none) try seeds.append(gpa, .{ .origin = @backingInt(dest_o), .loan = lid });
                        for (br.place.projs, 0..) |pr, pi| if (pr == .deref and pi > 0) base.trace.log("check.borrow_through_nested_view", "plain borrow of a place that derefs a view at projection {d}: loan is rooted at the holder, not the referent", .{pi});
                        if (br.place.root == .local and br.place.projs.len == 0) try linkContent(gpa, &edges, f, a.dest, f.getLocal(br.place.root.local).origin_var) else if (br.kind != .shared) base.trace.log("check.content_link_skipped", "exclusive borrow of a projected place: its contents are not linked to the holder's origin", .{});
                    },
                    .reborrow => |rb| {
                        if (rb.place.projs.len == 1) try linkContent(gpa, &edges, f, a.dest, f.getLocal(rb.source_view).content_origin_var) else base.trace.log("check.reborrow_through_projection", "reborrow path has {d} projection(s): loan stays rooted at the holder", .{rb.place.projs.len});
                        const src = active[rb.source_view.index()];
                        if (src != .none and dest_o != .none) try projects.append(gpa, .{ .src = @backingInt(src), .dest = @backingInt(dest_o), .path = rb.place.projs[1..], .point = stmt.point, .kind = rb.kind });
                    },
                    .use => |op| {
                        const so_opt = originOfOperand(f, active, op);
                        if (so_opt) |so| try addEdge(gpa, &edges, so, dest_o);
                        if (a.dest.root == .local and a.dest.projs.len == 0) {
                            const dcs = destComps(f, a.dest);
                            var prop = false;
                            if (op.place()) |sp| if (sp.root == .local and sp.projs.len == 0) {
                                const sl = f.getLocal(sp.root.local);
                                const n = @min(dcs.len, sl.component_origins.len);
                                if (n > 0) {
                                    prop = true;
                                    for (0..n) |ci| try addEdge(gpa, &edges, sl.component_origins[ci], dcs[ci]);
                                }
                                try linkContent(gpa, &edges, f, a.dest, sl.content_origin_var);
                            };
                            if (!prop) if (so_opt) |so| for (dcs) |co| try addEdge(gpa, &edges, so, co);
                        } else if (a.dest.root == .local and a.dest.projs.len > 0 and a.dest.projs[0] == .deref) {
                            if (so_opt) |so| try addEdge(gpa, &edges, so, f.getLocal(a.dest.root.local).content_origin_var);
                        } else if (so_opt != null) base.trace.log("check.projected_dest_no_origin", "view stored into a projected place: no origin constraint recorded", .{});
                    },
                    .aggregate => |ag| {
                        const comps = destComps(f, a.dest);
                        for (ag.fields, 0..) |fld, fi| if (originOfOperand(f, active, fld)) |fo| {
                            try addEdge(gpa, &edges, fo, dest_o);
                            if (fi < comps.len) try addEdge(gpa, &edges, fo, comps[fi]);
                        };
                    },
                    else => {},
                }
            },
            .call => |c| {
                const dest_o = resolveDestOrigin(f, c.dest, c.dest_origin);
                const comps = destComps(f, c.dest);
                if (c.callee == .direct) {
                    const csum = &summaries[c.callee.direct.index()];
                    if (dest_o != .none) for (csum.ret.items) |re| {
                        if (re.disjoint and comps.len > 0 and re.component == null) {
                            for (comps, 0..) |co, ci| if (co != .none) {
                                try emitRetOriginFlow(gpa, alloc, f, active, c.args, re.slot, co, stmt.point, @intCast(ci), &edges, &projects);
                                try addEdge(gpa, &edges, co, dest_o);
                            };
                        } else if (re.component == null and comps.len > 0) {
                            try emitRetOriginFlow(gpa, alloc, f, active, c.args, re.slot, dest_o, stmt.point, null, &edges, &projects);
                            for (comps) |co| try addEdge(gpa, &edges, dest_o, co);
                        } else {
                            const to = if (re.component) |ci| (if (ci < comps.len and comps[ci] != .none) comps[ci] else dest_o) else dest_o;
                            try emitRetOriginFlow(gpa, alloc, f, active, c.args, re.slot, to, stmt.point, if (re.disjoint) (re.component orelse 0) else null, &edges, &projects);
                            if (to != dest_o) try addEdge(gpa, &edges, to, dest_o);
                        }
                    };
                    try applyFlow(gpa, &edges, f, active, c.args, csum);
                } else try opaqueCallFlow(gpa, &edges, f, active, c.callee, c.args, dest_o, comps);
            },
            else => {},
        };
        // A tail call is a call: the callee's `ret` feeds this function's return origin and its `flow` still applies.
        if (blk.terminator.kind == .tail_call) {
            const tc = blk.terminator.kind.tail_call;
            const ret_o: nir.OriginVarId = if (f.ret_is_view) @fromBackingInt(f.origin_var_count) else .none;
            if (tc.callee == .direct) {
                const csum = &summaries[tc.callee.direct.index()];
                if (ret_o != .none) for (csum.ret.items) |re|
                    try emitRetOriginFlow(gpa, alloc, f, active, tc.args, re.slot, ret_o, blk.terminator.point, if (re.disjoint) @as(?u16, 0) else null, &edges, &projects);
                try applyFlow(gpa, &edges, f, active, tc.args, csum);
            } else try opaqueCallFlow(gpa, &edges, f, active, tc.callee, tc.args, ret_o, &.{});
        }
    }

    const origin_count = f.origin_var_count + @as(u32, @intFromBool(f.ret_is_view));
    var constraint_csr = try Csr(u32).buildFromEdges(gpa, origin_count, edges.items);
    errdefer constraint_csr.deinit(gpa);
    var scc = try base.tarjanScc(gpa, constraint_csr);
    defer scc.deinit(gpa);

    var by_point: std.AutoHashMapUnmanaged(struct { point: nir.StmtPoint, comp: u16, is_disjoint: bool }, std.ArrayList(LoanId)) = .empty;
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
            const ms = scc.components.slice(c_idx);
            for (ms[1..]) |m| _ = origin_mat.orRow(ms[0], m);
            for (ms[1..]) |m| _ = origin_mat.orRow(m, ms[0]);
            for (ms) |u| for (constraint_csr.slice(u)) |v| if (scc.comp_of[v] != c_idx) {
                _ = origin_mat.orRow(v, u);
            };
        }
        var next_first = end;
        for (projects.items) |pr| {
            var it = origin_mat.row(pr.src).iterator();
            parents: while (it.next()) |lid| {
                if (lid < first) continue;
                const parent = loans.items[lid];
                const gop = try by_point.getOrPut(alloc, .{ .point = pr.point, .comp = pr.disjoint_comp orelse 0, .is_disjoint = pr.disjoint_comp != null });
                if (!gop.found_existing) gop.value_ptr.* = .empty;
                if (gop.value_ptr.items.len != 0) {
                    try collectAncestors(gpa, loans.items, parent.id, &ancestors);
                    for (gop.value_ptr.items) |id| if (ancestors.contains(id)) continue :parents;
                }
                const place = try projectPlace(alloc, parent, if (parent.widened) &.{} else pr.path);
                const kind = pr.kind orelse switch (parent.kind) {
                    .concrete => |c| c.borrow_kind,
                    .pseudo => if (place.root == .local and f.getLocal(place.root.local).pass_mode == .mut_view) nir.BorrowKind.exclusive else .shared,
                };
                const widened = parent.widened or pr.widened;
                const dtag: ?DisjointTag = if (pr.disjoint_comp) |dc| .{ .root_loan = if (parent.disjoint_tag) |pt| pt.root_loan else parent.id, .point = pr.point, .comp = dc } else parent.disjoint_tag;
                for (gop.value_ptr.items) |id| {
                    const loan = &loans.items[id];
                    if (loan.kind.concrete.borrow_kind != kind or !loan.kind.concrete.place.eql(place)) continue;
                    if (std.mem.indexOfScalar(LoanId, loan.parents.items, parent.id) == null) try loan.parents.append(alloc, parent.id);
                    if (widened and !loan.widened) {
                        loan.widened = true;
                        next_first = @min(next_first, id);
                    }
                    continue :parents;
                }
                const id: LoanId = @intCast(loans.items.len);
                try gop.value_ptr.append(alloc, id);
                try loans.append(gpa, .{ .id = id, .widened = widened, .disjoint_tag = dtag, .kind = .{ .concrete = .{ .place = place, .creation_point = pr.point, .borrow_kind = kind } } });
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
        if (loan.kind == .concrete and loan.kind.concrete.place.root == .local)
            try local_loan_edges.append(gpa, .{ .from = @backingInt(loan.kind.concrete.place.root.local), .to = loan.id });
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
        if (blk.terminator.kind == .return_val) if (blk.terminator.kind.return_val) |rv| if (rv.place()) |rp| if (destComps(f, rp).len > 0) {
            for (destComps(f, rp), 0..) |co, ci| if (co != .none) try addRetFromRow(gpa, &origin_mat, loans.items, co.index(), @intCast(ci), &inferred_ret);
            continue;
        };
        if (returnOrigin(f, blk.terminator)) |ro| try addRetFromRow(gpa, &origin_mat, loans.items, ro.index(), null, &inferred_ret);
    }
    for (0..f.param_count) |pi| {
        const pl = f.param(pi);
        if (pl.content_origin_var == .none) continue;
        var it = origin_mat.row(pl.content_origin_var.index()).iterator();
        while (it.next()) |lid| if (lid != param_deref_pseudo[pi]) if (loans.items[lid].slot) |from_slot| {
            const pair = FlowPair{ .from = from_slot, .to = .{ .content = @intCast(pi) } };
            for (inferred_flow.items) |p| if (p.eql(pair)) break else {} else {
                const owned_from = try pair.from.owned(gpa);
                errdefer owned_from.deinit(gpa);
                try inferred_flow.append(gpa, .{ .from = owned_from, .to = try pair.to.owned(gpa) });
            }
        };
    }
    return .{ .arena = arena, .loans = try loans.toOwnedSlice(gpa), .origin_mat = origin_mat, .constraint_csr = constraint_csr, .local_loan_csr = local_loan_csr, .param_pseudo = param_pseudo, .param_deref_pseudo = param_deref_pseudo, .inferred_ret = inferred_ret, .inferred_flow = inferred_flow };
}

fn addRetFromRow(gpa: std.mem.Allocator, mat: *const DenseBitMatrix, loans: []const Loan, row: usize, comp: ?u16, out: *std.ArrayList(RetOrigin)) !void {
    var it = mat.row(row).iterator();
    while (it.next()) |lid| if (loans[lid].slot) |slot| {
        const entry = RetOrigin{ .slot = slot, .component = comp, .disjoint = loans[lid].disjoint_tag != null };
        for (out.items) |r| if (r.eql(entry)) break else {} else try out.append(gpa, try entry.owned(gpa));
    };
}

fn emitRetOriginFlow(gpa: std.mem.Allocator, alloc: std.mem.Allocator, f: *const nir.NirFn, active: []const nir.OriginVarId, args: []const nir.Operand, slot: OriginSlot, dest_o: nir.OriginVarId, point: nir.StmtPoint, dcomp: ?u16, edges: *std.ArrayList(Csr(u32).Edge), projects: anytype) !void {
    if (slot == .param_deref) {
        const d = slot.param_deref;
        if (d.param >= args.len) return;
        const src = originOfOperand(f, active, args[d.param]) orelse return;
        const path = try alloc.alloc(nir.Projection, d.fields.len);
        for (path, d.fields) |*proj, fld| proj.* = .{ .field = fld };
        try projects.append(gpa, .{ .src = @backingInt(src), .dest = @backingInt(dest_o), .path = path, .point = point, .widened = d.widened, .disjoint_comp = dcomp });
    } else if (originOfArgSlot(f, active, args, slot)) |ao| {
        if (dcomp != null) try projects.append(gpa, .{ .src = @backingInt(ao), .dest = @backingInt(dest_o), .path = &.{}, .point = point, .disjoint_comp = dcomp }) else try addEdge(gpa, edges, ao, dest_o);
    }
}

fn applyFlow(gpa: std.mem.Allocator, edges: *std.ArrayList(Csr(u32).Edge), f: *const nir.NirFn, active: []const nir.OriginVarId, args: []const nir.Operand, csum: *const FnSummary) !void {
    for (csum.flow.items) |pair| if (originOfArgSlot(f, active, args, pair.from)) |fo| if (contentOriginOfArgSlot(f, args, pair.to)) |to| try addEdge(gpa, edges, fo, to);
}

/// A call with no summary (function value or intrinsic): every view argument and the callee value itself
/// (its captures) may reach the result, and every view argument may be stored into the contents of any other.
fn opaqueCallFlow(gpa: std.mem.Allocator, edges: *std.ArrayList(Csr(u32).Edge), f: *const nir.NirFn, active: []const nir.OriginVarId, callee: nir.CallCallee, args: []const nir.Operand, dest_o: nir.OriginVarId, comps: []const nir.OriginVarId) !void {
    const callee_o: nir.OriginVarId = switch (callee) {
        .indirect_local => |l| if (active[l.index()] != .none) active[l.index()] else f.getLocal(l).origin_var,
        .indirect_param => |pi| f.param(pi).origin_var,
        .direct, .intrinsic => .none,
    };
    if (dest_o != .none) {
        try addEdge(gpa, edges, callee_o, dest_o);
        for (comps) |co| try addEdge(gpa, edges, callee_o, co);
        for (args) |arg| if (originOfOperand(f, active, arg)) |ao| {
            try addEdge(gpa, edges, ao, dest_o);
            for (comps) |co| try addEdge(gpa, edges, ao, co);
        };
    }
    for (args, 0..) |da, di| if (da.place()) |dp| if (dp.root == .local) {
        const dc = f.getLocal(dp.root.local).content_origin_var;
        if (dc != .none) for (args, 0..) |sa, si| if (si != di) if (originOfOperand(f, active, sa)) |ao| try addEdge(gpa, edges, ao, dc);
    };
    if (callee == .indirect_local or callee == .indirect_param) base.trace.log("check.indirect_call_captures_untracked", "indirect call: argument flow into the callee's captures is not modeled", .{});
}

fn linkContent(gpa: std.mem.Allocator, edges: *std.ArrayList(Csr(u32).Edge), f: *const nir.NirFn, dest: nir.Place, src: nir.OriginVarId) !void {
    if (src == .none or dest.root != .local or dest.projs.len != 0) return;
    const content = f.getLocal(dest.root.local).content_origin_var;
    try addEdge(gpa, edges, src, content);
    try addEdge(gpa, edges, content, src);
}

pub fn returnOrigin(f: *const nir.NirFn, term: nir.Terminator) ?nir.OriginVarId {
    if (!f.ret_is_view) return null;
    return switch (term.kind) {
        .return_val => |rv| originOfOperand(f, null, rv orelse return null),
        .tail_call => @fromBackingInt(f.origin_var_count),
        else => null,
    };
}

fn resolveDestOrigin(f: *const nir.NirFn, dest: nir.Place, ssa: nir.OriginVarId) nir.OriginVarId {
    return if (ssa != .none) ssa else if (dest.root == .local and dest.projs.len == 0) f.getLocal(dest.root.local).origin_var else .none;
}

pub fn originOfOperand(f: *const nir.NirFn, active: ?[]const nir.OriginVarId, op: nir.Operand) ?nir.OriginVarId {
    const place = op.place() orelse return null;
    if (place.root != .local) return null;
    const l = f.getLocal(place.root.local);
    if (place.projs.len == 1 and place.projs[0] == .field and place.projs[0].field < l.component_origins.len and l.component_origins[place.projs[0].field] != .none)
        return l.component_origins[place.projs[0].field];
    if (place.projs.len > 0 and place.projs[0] == .deref and l.content_origin_var != .none) return l.content_origin_var;
    if (active) |ao| if (ao[place.root.local.index()] != .none) return ao[place.root.local.index()];
    return if (l.origin_var != .none) l.origin_var else null;
}

fn originOfArgSlot(f: *const nir.NirFn, active: []const nir.OriginVarId, args: []const nir.Operand, slot: OriginSlot) ?nir.OriginVarId {
    return switch (slot) {
        .param => |pi| if (pi < args.len) originOfOperand(f, active, args[pi]) else null,
        .content => contentOriginOfArgSlot(f, args, slot),
        .param_deref => |d| if (d.param < args.len) originOfOperand(f, active, args[d.param]) else null,
    };
}

fn contentOriginOfArgSlot(f: *const nir.NirFn, args: []const nir.Operand, slot: OriginSlot) ?nir.OriginVarId {
    const pi: u16 = switch (slot) {
        .param, .content => |i| i,
        .param_deref => |d| d.param,
    };
    if (pi >= args.len) return null;
    const p = args[pi].place() orelse return null;
    return if (p.root == .local and f.getLocal(p.root.local).content_origin_var != .none) f.getLocal(p.root.local).content_origin_var else null;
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

pub fn slotOfLoan(alloc: std.mem.Allocator, f: *const nir.NirFn, loan: Loan) !?OriginSlot {
    return switch (loan.kind) {
        .pseudo => |s| s,
        .concrete => |c| if (c.place.root != .local) null else blk: {
            const l = f.getLocal(c.place.root.local);
            if (!l.is_param or !l.is_view or c.place.projs.len == 0) break :blk null;
            if (c.place.projs[0] != .deref) {
                base.trace.log("check.view_param_own_field_slot", "loan on a by-value view parameter's own storage is given a returnable `param` slot", .{});
                break :blk .{ .param = l.param_index };
            }
            const suf = c.place.projs[1..];
            if (suf.len > 0 and suf[0] == .deref and l.content_origin_var != .none and c.borrow_kind == .shared) break :blk .{ .content = l.param_index };
            var n: usize = 0;
            while (n < suf.len and suf[n] == .field) n += 1;
            const fields = try alloc.alloc(u16, n);
            for (fields, suf[0..n]) |*fld, proj| fld.* = proj.field;
            var slot = OriginSlot.pointee(l.param_index, fields);
            slot.param_deref.widened = loan.widened or n < suf.len;
            break :blk slot;
        },
    };
}

test "substitute a returned field through a parameter reborrow" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const header = try projectPlace(arena.allocator(), .{ .id = 0, .kind = .{ .pseudo = .{ .param = 1 } } }, &.{.{ .field = 2 }});
    const title = try projectPlace(arena.allocator(), .{ .id = 1, .kind = .{ .concrete = .{ .place = header, .borrow_kind = .shared, .creation_point = 1 } } }, &.{.{ .field = 3 }});
    try std.testing.expect(title.eql(.{ .root = .{ .local = nir.NirLocalId.from(1) }, .projs = &.{ .deref, .{ .field = 2 }, .{ .field = 3 } } }));
}
