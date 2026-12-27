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
    /// Per local: the origin variable holding what is reachable *through* the local's views (depth >= 2), or `.none`.
    content_vars: []nir.OriginVarId,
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
        gpa.free(self.content_vars);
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

/// A by-value view (view struct, closure, tuple, generic value) can hold views that themselves hold views.
/// Lowering only allocates a content origin for `&`/`&mut` of a view-kind type, so the others get one here.
pub fn hasContent(mod: *const nir.NirModule, l: *const nir.NirLocal) bool {
    if (l.content_origin_var != .none) return true;
    const arena = mod.type_arena orelse return false;
    return l.is_view and arena.getMono(l.ty) != .ref_ty;
}

/// Positions in a place where a *view* is dereferenced, i.e. where the memory named stops belonging to the
/// root local and belongs to a referent. Derefs of owning pointers (Box) stay inside the root's own storage.
pub const ViewDerefs = struct {
    idx: [4]u8 = undefined,
    n: u8 = 0,
    /// The first entry is known from the types to be a `&`/`&mut` deref (not merely "could not tell").
    first_certain: bool = false,
};

pub fn viewDerefs(mod: *const nir.NirModule, f: *const nir.NirFn, place: nir.Place) ViewDerefs {
    var out: ViewDerefs = .{};
    if (place.root != .local or !f.getLocal(place.root.local).is_view) return out;
    const arena = mod.type_arena;
    var cur: ?nir.ir.ResolvedPlace = if (arena != null) .{ .ty = f.getLocal(place.root.local).ty } else null;
    for (place.projs, 0..) |pr, i| {
        if (pr == .deref) {
            const mono: ?types.MonoType = if (cur) |c| arena.?.getMono(c.ty) else null;
            const owning = if (mono) |m| m == .named or m == .raw_ptr else false;
            if (!owning and out.n < out.idx.len and i <= std.math.maxInt(u8)) {
                if (out.n == 0) out.first_certain = mono != null and mono.? == .ref_ty;
                out.idx[out.n] = @intCast(i);
                out.n += 1;
            }
        }
        if (cur) |c| cur = nir.ir.stepProjection(arena.?, c, pr);
    }
    return out;
}

/// Origin of the view stored at `place.projs[0..end]`, where that prefix contains no view deref.
pub fn viewOriginVar(f: *const nir.NirFn, place: nir.Place, end: usize) nir.OriginVarId {
    const l = f.getLocal(place.root.local);
    if (end >= 1 and place.projs[0] == .field and place.projs[0].field.index < l.component_origins.len and l.component_origins[place.projs[0].field.index] != .none)
        return l.component_origins[place.projs[0].field.index];
    return l.origin_var;
}

const Project = struct { src: u32, dest: u32, path: []const nir.Projection, point: nir.StmtPoint, kind: ?nir.BorrowKind = null, widened: bool = false, disjoint_comp: ?u16 = null, two_phase_local: ?nir.NirLocalId = null };

fn contentOfRoot(cv: []const nir.OriginVarId, place: nir.Place) nir.OriginVarId {
    return if (place.root == .local) cv[place.root.local.index()] else .none;
}

fn linkBoth(gpa: std.mem.Allocator, edges: *std.ArrayList(Csr(u32).Edge), a: nir.OriginVarId, b: nir.OriginVarId) !void {
    if (a == b) return;
    try addEdge(gpa, edges, a, b);
    try addEdge(gpa, edges, b, a);
}

pub fn slotParam(slot: OriginSlot) u16 {
    return switch (slot) {
        .param, .content => |i| i,
        .param_deref => |d| d.param,
    };
}

/// False only when the types prove the operand's value holds no view; such a value carries no origin.
fn valueMayBeView(mod: *const nir.NirModule, f: *const nir.NirFn, op: nir.Operand) bool {
    const place = op.place() orelse return false;
    const arena = mod.type_arena orelse return true;
    const rp = mod.resolvePlace(arena, f, place) orelse return true;
    return arena.isViewKind(rp.ty);
}

pub fn analyzeOrigin(gpa: std.mem.Allocator, mod: *const nir.NirModule, f: *const nir.NirFn, summaries: []const FnSummary) !OriginResult {
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const alloc = arena.allocator();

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

    // Origin variables: [0, origin_var_count) from lowering, then the return origin, then synthetic contents.
    var origin_count: u32 = f.origin_var_count + 1;
    const cv = try gpa.alloc(nir.OriginVarId, f.locals.len);
    errdefer gpa.free(cv);
    for (f.locals, cv) |*l, *c| {
        c.* = l.content_origin_var;
        if (c.* == .none and hasContent(mod, l)) {
            c.* = @fromBackingInt(origin_count);
            origin_count += 1;
        }
    }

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
        if (cv[pi] != .none) try seeds.append(gpa, .{ .origin = @backingInt(cv[pi]), .loan = ldp });
    }

    const active = try gpa.alloc(nir.OriginVarId, f.locals.len);
    defer gpa.free(active);
    for (f.blocks) |blk| {
        for (f.locals, 0..) |l, i| active[i] = l.origin_var;
        for (blk.stmts) |stmt| switch (stmt.kind) {
            .assign => |a| {
                const dest_o = resolveDestOrigin(f, a.dest, a.ssa_origin);
                const dest_c = contentOfRoot(cv, a.dest);
                if (a.dest.root == .local and a.dest.projs.len == 0 and a.ssa_origin != .none) {
                    const dl = f.getLocal(a.dest.root.local);
                    if (a.ssa_origin != dl.origin_var) try addEdge(gpa, &edges, a.ssa_origin, dl.origin_var);
                    active[a.dest.root.local.index()] = a.ssa_origin;
                }
                switch (a.rvalue) {
                    .borrow, .reborrow => {
                        const place: nir.Place, const kind: nir.BorrowKind, const two_phase: bool = switch (a.rvalue) {
                            .borrow => |br| .{ br.place, br.kind, br.two_phase },
                            .reborrow => |rb| .{ rb.place, rb.kind, false },
                            else => unreachable,
                        };
                        const two_phase_local = if (two_phase and a.dest.root == .local) a.dest.root.local else null;
                        const vd = viewDerefs(mod, f, place);
                        // No view deref: the loan is on the root's own storage. If the first deref could not be
                        // classified, keep that loan in addition to the ones derived on the referents.
                        if (a.rvalue == .borrow and (vd.n == 0 or !vd.first_certain)) {
                            const lid: LoanId = @intCast(loans.items.len);
                            try loans.append(gpa, .{ .id = lid, .kind = .{ .concrete = .{ .place = place, .borrow_kind = kind, .creation_point = stmt.point, .two_phase_local = two_phase_local } } });
                            if (dest_o != .none) try seeds.append(gpa, .{ .origin = @backingInt(dest_o), .loan = lid });
                        }
                        // Each view deref moves the borrowed memory to a referent: one level through the origin of
                        // the view being dereferenced, every deeper level through the root's (folded) contents.
                        if (dest_o != .none) for (vd.idx[0..vd.n], 0..) |d, level| {
                            const li = place.root.local.index();
                            const src: nir.OriginVarId = if (level > 0) cv[li] else if (d == 0 and active[li] != .none) active[li] else viewOriginVar(f, place, d);
                            if (src != .none) try projects.append(gpa, .{ .src = @backingInt(src), .dest = @backingInt(dest_o), .path = place.projs[d + 1 ..], .point = stmt.point, .kind = kind, .two_phase_local = two_phase_local });
                        };
                        // What the new view can reach through its pointee.
                        if (place.root == .local) {
                            const contents = cv[place.root.local.index()];
                            const direct = if (vd.n == 0) viewOriginVar(f, place, place.projs.len) else .none;
                            for ([_]nir.OriginVarId{ contents, direct }) |src| {
                                try addEdge(gpa, &edges, src, dest_c);
                                if (kind != .shared) try addEdge(gpa, &edges, dest_c, src);
                            }
                        }
                    },
                    .use => |op| if (valueMayBeView(mod, f, op)) {
                        const so_opt = originOfOperand(f, cv, active, op);
                        if (a.dest.root == .local and a.dest.projs.len == 0) {
                            if (so_opt) |so| try addEdge(gpa, &edges, so, dest_o);
                            const dcs = destComps(f, a.dest);
                            var prop = false;
                            if (op.place()) |sp| if (sp.root == .local and sp.projs.len == 0) {
                                const sl = f.getLocal(sp.root.local);
                                const n = @min(dcs.len, sl.component_origins.len);
                                if (n > 0) {
                                    prop = true;
                                    for (0..n) |ci| try addEdge(gpa, &edges, sl.component_origins[ci], dcs[ci]);
                                }
                            };
                            if (!prop) if (so_opt) |so| for (dcs) |co| try addEdge(gpa, &edges, so, co);
                        } else if (a.dest.root == .local) if (so_opt) |so| {
                            // A view stored into part of a local: weak update of whatever owns that part.
                            const dl = f.getLocal(a.dest.root.local);
                            const through_view = viewDerefs(mod, f, a.dest).n > 0;
                            if (through_view and dest_c != .none) {
                                try addEdge(gpa, &edges, so, dest_c);
                            } else {
                                try addEdge(gpa, &edges, so, dl.origin_var);
                                try addEdge(gpa, &edges, so, viewOriginVar(f, a.dest, a.dest.projs.len));
                            }
                        };
                        if (op.place()) |sp| try linkBoth(gpa, &edges, dest_c, contentOfRoot(cv, sp));
                    },
                    .aggregate => |ag| {
                        const comps = destComps(f, a.dest);
                        for (ag.fields, 0..) |fld, fi| if (valueMayBeView(mod, f, fld)) {
                            if (originOfOperand(f, cv, active, fld)) |fo| {
                                try addEdge(gpa, &edges, fo, dest_o);
                                if (fi < comps.len) try addEdge(gpa, &edges, fo, comps[fi]);
                            }
                            if (fld.place()) |fp| try linkBoth(gpa, &edges, dest_c, contentOfRoot(cv, fp));
                        };
                    },
                    else => {},
                }
            },
            .call => |c| {
                const dest_o = resolveDestOrigin(f, c.dest, c.dest_origin);
                const dest_c = contentOfRoot(cv, c.dest);
                const comps = destComps(f, c.dest);
                if (c.callee == .direct) {
                    const csum = &summaries[c.callee.direct.index()];
                    if (dest_o != .none) for (csum.ret.items) |re| {
                        if (re.disjoint and comps.len > 0 and re.component == null) {
                            for (comps, 0..) |co, ci| if (co != .none) {
                                try emitRetOriginFlow(gpa, alloc, f, cv, active, c.args, re.slot, co, stmt.point, @intCast(ci), &edges, &projects);
                                try addEdge(gpa, &edges, co, dest_o);
                            };
                        } else if (re.component == null and comps.len > 0) {
                            try emitRetOriginFlow(gpa, alloc, f, cv, active, c.args, re.slot, dest_o, stmt.point, null, &edges, &projects);
                            for (comps) |co| try addEdge(gpa, &edges, dest_o, co);
                        } else {
                            const to = if (re.component) |ci| (if (ci < comps.len and comps[ci] != .none) comps[ci] else dest_o) else dest_o;
                            try emitRetOriginFlow(gpa, alloc, f, cv, active, c.args, re.slot, to, stmt.point, if (re.disjoint) (re.component orelse 0) else null, &edges, &projects);
                            if (to != dest_o) try addEdge(gpa, &edges, to, dest_o);
                        }
                    };
                    // A split can write back through its piece without retaining the other pieces.
                    for (csum.ret.items) |re| if (slotParam(re.slot) < c.args.len) {
                        const ap = c.args[slotParam(re.slot)].place() orelse continue;
                        const source = contentOfRoot(cv, ap);
                        try addEdge(gpa, &edges, dest_c, source);
                        if (!re.disjoint or re.slot != .content) try addEdge(gpa, &edges, source, dest_c);
                    };
                    try applyFlow(gpa, &edges, f, cv, active, c.args, csum);
                } else try opaqueCallFlow(gpa, &edges, f, cv, active, c.callee, c.args, dest_o, dest_c, comps);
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
                    try emitRetOriginFlow(gpa, alloc, f, cv, active, tc.args, re.slot, ret_o, blk.terminator.point, if (re.disjoint) @as(?u16, 0) else null, &edges, &projects);
                try applyFlow(gpa, &edges, f, cv, active, tc.args, csum);
            } else try opaqueCallFlow(gpa, &edges, f, cv, active, tc.callee, tc.args, ret_o, .none, &.{});
        }
    }

    var constraint_csr = try Csr(u32).buildFromEdges(gpa, origin_count, edges.items);
    errdefer constraint_csr.deinit(gpa);
    var scc = try base.tarjanScc(gpa, constraint_csr);
    defer scc.deinit(gpa);

    var by_point: std.AutoHashMapUnmanaged(struct { point: nir.StmtPoint, dest: u32, disjoint_comp: ?u16 }, std.ArrayList(LoanId)) = .empty;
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
                // An exclusive view is never derived through a shared loan; a coarse origin (one per struct,
                // folded contents) may still list one, so it is not a possible parent.
                if (pr.kind) |k| if (k != .shared and parent.kind == .concrete and parent.kind.concrete.borrow_kind == .shared) continue;
                const gop = try by_point.getOrPut(alloc, .{ .point = pr.point, .dest = pr.dest, .disjoint_comp = pr.disjoint_comp });
                if (!gop.found_existing) gop.value_ptr.* = .empty;
                if (gop.value_ptr.items.len != 0) {
                    try collectAncestors(gpa, loans.items, parent.id, &ancestors);
                    for (gop.value_ptr.items) |id| if (ancestors.contains(id)) {
                        // A repeated projection can reach any descendant of the first iteration.
                        if (!loans.items[id].widened) {
                            loans.items[id].widened = true;
                            next_first = @min(next_first, id);
                        }
                        continue :parents;
                    };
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
                try loans.append(gpa, .{ .id = id, .widened = widened, .disjoint_tag = dtag, .kind = .{ .concrete = .{ .place = place, .creation_point = pr.point, .borrow_kind = kind, .two_phase_local = pr.two_phase_local } } });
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
        loan.slot = try slotOfLoan(alloc, mod, f, cv, loan.*);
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
        if (returnOrigin(f, cv, blk.terminator)) |ro| try addRetFromRow(gpa, &origin_mat, loans.items, ro.index(), null, &inferred_ret);
    }
    for (0..f.param_count) |pi| {
        if (cv[pi] == .none or f.param(pi).pass_mode == .shared_view) continue;
        var it = origin_mat.row(cv[pi].index()).iterator();
        while (it.next()) |lid| if (lid != param_deref_pseudo[pi]) if (loans.items[lid].slot) |from_slot| {
            const pair = FlowPair{ .from = from_slot, .to = .{ .content = @intCast(pi) } };
            for (inferred_flow.items) |p| if (p.eql(pair)) break else {} else {
                const owned_from = try pair.from.owned(gpa);
                errdefer owned_from.deinit(gpa);
                try inferred_flow.append(gpa, .{ .from = owned_from, .to = try pair.to.owned(gpa) });
            }
        };
    }
    return .{ .arena = arena, .loans = try loans.toOwnedSlice(gpa), .origin_mat = origin_mat, .constraint_csr = constraint_csr, .local_loan_csr = local_loan_csr, .param_pseudo = param_pseudo, .param_deref_pseudo = param_deref_pseudo, .content_vars = cv, .inferred_ret = inferred_ret, .inferred_flow = inferred_flow };
}

fn addRetFromRow(gpa: std.mem.Allocator, mat: *const DenseBitMatrix, loans: []const Loan, row: usize, comp: ?u16, out: *std.ArrayList(RetOrigin)) !void {
    var it = mat.row(row).iterator();
    while (it.next()) |lid| if (loans[lid].slot) |slot| {
        const entry = RetOrigin{ .slot = slot, .component = comp, .disjoint = loans[lid].disjoint_tag != null };
        for (out.items) |r| if (r.eql(entry)) break else {} else try out.append(gpa, try entry.owned(gpa));
    };
}

fn emitRetOriginFlow(gpa: std.mem.Allocator, alloc: std.mem.Allocator, f: *const nir.NirFn, cv: []const nir.OriginVarId, active: []const nir.OriginVarId, args: []const nir.Operand, slot: OriginSlot, dest_o: nir.OriginVarId, point: nir.StmtPoint, dcomp: ?u16, edges: *std.ArrayList(Csr(u32).Edge), projects: *std.ArrayList(Project)) !void {
    if (slot == .param_deref) {
        const d = slot.param_deref;
        if (d.param >= args.len) return;
        const src = originOfOperand(f, cv, active, args[d.param]) orelse return;
        const path = try alloc.alloc(nir.Projection, d.fields.len);
        for (path, d.fields) |*proj, fld| proj.* = .{ .field = .{ .index = fld } };
        try projects.append(gpa, .{ .src = @backingInt(src), .dest = @backingInt(dest_o), .path = path, .point = point, .widened = d.widened, .disjoint_comp = dcomp });
    } else if (originOfArgSlot(f, cv, active, args, slot)) |ao| {
        if (dcomp != null) try projects.append(gpa, .{ .src = @backingInt(ao), .dest = @backingInt(dest_o), .path = &.{}, .point = point, .disjoint_comp = dcomp }) else try addEdge(gpa, edges, ao, dest_o);
    }
}

fn applyFlow(gpa: std.mem.Allocator, edges: *std.ArrayList(Csr(u32).Edge), f: *const nir.NirFn, cv: []const nir.OriginVarId, active: []const nir.OriginVarId, args: []const nir.Operand, csum: *const FnSummary) !void {
    for (csum.flow.items) |pair| if (originOfArgSlot(f, cv, active, args, pair.from)) |fo| if (contentOriginOfArgSlot(cv, args, pair.to)) |to| try addEdge(gpa, edges, fo, to);
}

/// A call with no summary (function value or intrinsic). Everything visible at the call — each view argument,
/// what it reaches, and the callee value with its captures — may reach the result, may be stored into the
/// contents of another argument. Rule 37 forbids stores into captures.
fn opaqueCallFlow(gpa: std.mem.Allocator, edges: *std.ArrayList(Csr(u32).Edge), f: *const nir.NirFn, cv: []const nir.OriginVarId, active: []const nir.OriginVarId, callee: nir.CallCallee, args: []const nir.Operand, dest_o: nir.OriginVarId, dest_c: nir.OriginVarId, comps: []const nir.OriginVarId) !void {
    const callee_l = callee.local(f);
    const callee_o: nir.OriginVarId = if (callee_l) |l| originOfOperand(f, cv, active, .{ .copy = nir.Place.local(l) }) orelse .none else .none;
    const callee_c: nir.OriginVarId = if (callee_l) |l| cv[l.index()] else .none;
    for ([_]nir.OriginVarId{ callee_o, callee_c }) |src| {
        for ([_]nir.OriginVarId{ dest_o, dest_c }) |to| try addEdge(gpa, edges, src, to);
        for (comps) |co| try addEdge(gpa, edges, src, co);
    }
    for (args, 0..) |sa, si| {
        const so = originOfOperand(f, cv, active, sa) orelse .none;
        const sc: nir.OriginVarId = if (sa.place()) |sp| contentOfRoot(cv, sp) else .none;
        try addEdge(gpa, edges, dest_c, sc);
        for ([_]nir.OriginVarId{ so, sc }) |src| {
            for ([_]nir.OriginVarId{ dest_o, dest_c }) |to| try addEdge(gpa, edges, src, to);
            for (comps) |co| try addEdge(gpa, edges, src, co);
            for (args, 0..) |da, di| if (si != di) if (da.place()) |dp| try addEdge(gpa, edges, src, contentOfRoot(cv, dp));
        }
        if (sa.place()) |sp| for ([_]nir.OriginVarId{ callee_o, callee_c }) |src| try addEdge(gpa, edges, src, contentOfRoot(cv, sp));
    }
}

pub fn returnOrigin(f: *const nir.NirFn, cv: []const nir.OriginVarId, term: nir.Terminator) ?nir.OriginVarId {
    if (!f.ret_is_view) return null;
    return switch (term.kind) {
        .return_val => |rv| originOfOperand(f, cv, null, rv orelse return null),
        .tail_call => @fromBackingInt(f.origin_var_count),
        else => null,
    };
}

fn resolveDestOrigin(f: *const nir.NirFn, dest: nir.Place, ssa: nir.OriginVarId) nir.OriginVarId {
    return if (ssa != .none) ssa else if (dest.root == .local and dest.projs.len == 0) f.getLocal(dest.root.local).origin_var else .none;
}

/// Origin of the view value an operand reads: through any view deref it is the root's contents, otherwise the
/// root's own origin (per component for tuples).
pub fn originOfOperand(f: *const nir.NirFn, cv: []const nir.OriginVarId, active: ?[]const nir.OriginVarId, op: nir.Operand) ?nir.OriginVarId {
    const place = op.place() orelse return null;
    if (place.root != .local) return null;
    const l = f.getLocal(place.root.local);
    const c = cv[place.root.local.index()];
    if (c != .none) for (place.projs) |pr| if (pr == .deref) return c;
    if (place.projs.len >= 1 and place.projs[0] == .field and place.projs[0].field.index < l.component_origins.len and l.component_origins[place.projs[0].field.index] != .none)
        return l.component_origins[place.projs[0].field.index];
    if (active) |ao| if (ao[place.root.local.index()] != .none) return ao[place.root.local.index()];
    return if (l.origin_var != .none) l.origin_var else null;
}

fn originOfArgSlot(f: *const nir.NirFn, cv: []const nir.OriginVarId, active: []const nir.OriginVarId, args: []const nir.Operand, slot: OriginSlot) ?nir.OriginVarId {
    return switch (slot) {
        .param => |pi| if (pi < args.len) originOfOperand(f, cv, active, args[pi]) else null,
        .content => contentOriginOfArgSlot(cv, args, slot),
        .param_deref => |d| if (d.param < args.len) originOfOperand(f, cv, active, args[d.param]) else null,
    };
}

fn contentOriginOfArgSlot(cv: []const nir.OriginVarId, args: []const nir.Operand, slot: OriginSlot) ?nir.OriginVarId {
    const pi = slotParam(slot);
    if (pi >= args.len) return null;
    const c = contentOfRoot(cv, args[pi].place() orelse return null);
    return if (c != .none) c else null;
}

fn innerViewShared(mod: *const nir.NirModule, ty: types.MonoTypeId) bool {
    const arena = mod.type_arena orelse return false;
    const outer = arena.getMono(ty);
    if (outer != .ref_ty) return false;
    const inner = arena.getMono(outer.ref_ty.inner);
    return outer.ref_ty.kind == .shared and inner == .ref_ty and inner.ref_ty.kind == .shared;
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

pub fn slotOfLoan(alloc: std.mem.Allocator, mod: *const nir.NirModule, f: *const nir.NirFn, cv: []const nir.OriginVarId, loan: Loan) !?OriginSlot {
    return switch (loan.kind) {
        .pseudo => |s| s,
        .concrete => |c| if (c.place.root != .local) null else blk: {
            const l = f.getLocal(c.place.root.local);
            if (!l.is_param or !l.is_view or c.place.projs.len == 0) break :blk null;
            // The parameter's own storage dies with the frame; only what its views point to outlives the call.
            if (c.place.projs[0] != .deref) break :blk null;
            const suf = c.place.projs[1..];
            // A shared loan behind the parameter's inner view is a copy of what that view reaches, so it
            // depends only on the contents, but only when every pointer on the way is a shared `&`: through
            // an inner `&mut` (`p: & &mut T`, `&**p`) the result is also bounded by the outer borrow `p`.
            if (suf.len > 0 and suf[0] == .deref and cv[c.place.root.local.index()] != .none and c.borrow_kind == .shared and innerViewShared(mod, l.ty)) break :blk .{ .content = l.param_index };
            var n: usize = 0;
            while (n < suf.len and suf[n] == .field) n += 1;
            const fields = try alloc.alloc(u16, n);
            for (fields, suf[0..n]) |*fld, proj| fld.* = proj.field.index;
            var slot = OriginSlot.pointee(l.param_index, fields);
            slot.param_deref.widened = loan.widened or n < suf.len;
            break :blk slot;
        },
    };
}

test "substitute a returned field through a parameter reborrow" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const header = try projectPlace(arena.allocator(), .{ .id = 0, .kind = .{ .pseudo = .{ .param = 1 } } }, &.{.{ .field = .{ .index = 2 } }});
    const title = try projectPlace(arena.allocator(), .{ .id = 1, .kind = .{ .concrete = .{ .place = header, .borrow_kind = .shared, .creation_point = 1 } } }, &.{.{ .field = .{ .index = 3 } }});
    try std.testing.expect(title.eql(.{ .root = .{ .local = nir.NirLocalId.from(1) }, .projs = &.{ .deref, .{ .field = .{ .index = 2 } }, .{ .field = .{ .index = 3 } } } }));
}
