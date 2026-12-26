const std = @import("std");
const base = @import("mutual_base");
const types = @import("mutual_types");
const nir = @import("mutual_nir");

const Csr = base.Csr;
const DenseBitMatrix = base.DenseBitMatrix;
const OriginSlot = types.OriginSlot;
const FlowPair = types.FlowPair;
const FnSummary = types.FnSummary;

pub const LoanId = u32;

pub const LoanKind = union(enum) {
    /// Concrete loan `(place, shared/exclusive/out, creation_point)`
    concrete: struct {
        place: nir.Place,
        borrow_kind: nir.BorrowKind,
        creation_point: nir.StmtPoint,
        /// Non-null if this loan is a two-phase borrow reserved into this temp local
        two_phase_local: ?nir.NirLocalId = null,
    },
    /// Pseudo-loan `π(p)`, `π(*p)`, or `π(static)` (design doc p. 9)
    pseudo: OriginSlot,
};

pub const Loan = struct {
    id: LoanId,
    parents: std.ArrayList(LoanId) = .empty,
    widened: bool = false,
    slot: ?OriginSlot = null,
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
    /// OriginVar x Loan dense bit matrix `O[v]` (design doc p. 8)
    origin_mat: DenseBitMatrix,
    /// Origin inclusion constraint graph as CSR (design doc p. 8)
    constraint_csr: Csr(u32),
    /// Loan index per root local as CSR (design doc p. 8)
    local_loan_csr: Csr(LoanId),
    /// Loan index per static root as CSR
    static_loan_csr: Csr(LoanId),
    /// Pseudo-loan IDs for parameters `p` and `*p`
    param_pseudo: []LoanId,
    param_deref_pseudo: []LoanId,
    /// Extracted return origin slots for summary `ret`
    inferred_ret: std.ArrayList(OriginSlot) = .empty,
    /// Extracted flow pairs for summary `flow`
    inferred_flow: std.ArrayList(FlowPair) = .empty,

    pub fn deinit(self: *OriginResult, gpa: std.mem.Allocator) void {
        self.arena.deinit();
        gpa.free(self.loans);
        self.origin_mat.deinit(gpa);
        self.constraint_csr.deinit(gpa);
        self.local_loan_csr.deinit(gpa);
        self.static_loan_csr.deinit(gpa);
        gpa.free(self.param_pseudo);
        gpa.free(self.param_deref_pseudo);
        self.inferred_ret.deinit(gpa);
        self.inferred_flow.deinit(gpa);
    }
};

/// Flow-Insensitive Origin Construction (design doc p. 9).
pub fn analyzeOrigin(
    gpa: std.mem.Allocator,
    mod: *const nir.NirModule,
    f: *const nir.NirFn,
    summaries: []const FnSummary,
) !OriginResult {
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const alloc = arena.allocator();
    const Project = struct { src: u32, dest: u32, path: []const nir.Projection, point: nir.StmtPoint, kind: ?nir.BorrowKind = null, widened: bool = false };
    var projects: std.ArrayList(Project) = .empty;
    defer projects.deinit(gpa);
    var loans: std.ArrayList(Loan) = .empty;
    errdefer loans.deinit(gpa);

    var local_loan_edges: std.ArrayList(Csr(LoanId).Edge) = .empty;
    defer local_loan_edges.deinit(gpa);
    var static_loan_edges: std.ArrayList(Csr(LoanId).Edge) = .empty;
    defer static_loan_edges.deinit(gpa);

    // Constraint edges: `src -> dst` means `O[src] ⊆ O[dst]`
    var edges: std.ArrayList(Csr(u32).Edge) = .empty;
    defer edges.deinit(gpa);

    // Track seeds `(origin_var, loan_id)` to populate matrix once total loan count is known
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
        if (l.content_origin_var != .none) {
            try seeds.append(gpa, .{ .origin = @backingInt(l.content_origin_var), .loan = lid_dp });
        }
    }

    // Track latest SSA origin for each local (simple mapping for single/multi defs)
    const active_origin = try gpa.alloc(nir.OriginVarId, f.locals.len);
    defer gpa.free(active_origin);

    // Collect loans & inclusion constraints across all blocks and statements
    for (f.blocks) |blk| {
        // SSA overrides are block-local. At joins the canonical origin includes every incoming definition.
        for (f.locals, 0..) |l, i| active_origin[i] = l.origin_var;
        // View tail calls write directly to the function's shared return origin.
        const tail = f.ret_is_view and blk.terminator.kind == .tail_call;
        for (0..blk.stmts.len + @as(usize, @intFromBool(tail))) |si| {
            const stmt = if (si < blk.stmts.len) blk.stmts[si] else nir.Stmt{
                .point = blk.terminator.point,
                .span = blk.terminator.span,
                .kind = .{ .call = .{
                    .callee = blk.terminator.kind.tail_call.callee,
                    .args = blk.terminator.kind.tail_call.args,
                    .dest = nir.Place.local(.none),
                    .dest_origin = @fromBackingInt(f.origin_var_count),
                } },
            };
            switch (stmt.kind) {
                .assign => |a| {
                    const dest_o = resolveDestOrigin(f, a.dest, a.ssa_origin);
                    // Update active origin for SSA local
                    if (a.dest.root == .local and a.dest.projs.len == 0 and a.ssa_origin != .none) {
                        const dst_l = f.getLocal(a.dest.root.local);
                        if (dst_l.origin_var != .none and a.ssa_origin != dst_l.origin_var) {
                            // Also connect SSA def into local's canonical origin for flow-insensitive merges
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
                            if (br.place.root == .local and br.place.projs.len == 0)
                                try linkContent(gpa, &edges, f, a.dest, f.getLocal(br.place.root.local).origin_var);
                        },
                        .reborrow => |rb| {
                            if (rb.place.projs.len == 1)
                                try linkContent(gpa, &edges, f, a.dest, f.getLocal(rb.source_view).content_origin_var);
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
                            switch (op) {
                                .copy, .move => |p| if (p.root == .local and p.projs.len == 0)
                                    try linkContent(gpa, &edges, f, a.dest, f.getLocal(p.root.local).content_origin_var),
                                .constant => {},
                            }
                            // Rule: `*m = w` (m is `&mut` to view-kind) -> `O[w] ⊆ content(m)` (p. 9)!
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
                            // View struct / closure creation: each field/capture origin ⊆ O[v] (p. 9)
                            if (dest_o != .none) {
                                for (ag.fields) |fld| {
                                    if (originOfOperand(f, active_origin, fld)) |fo| {
                                        try edges.append(gpa, .{ .from = @backingInt(fo), .to = @backingInt(dest_o) });
                                    }
                                }
                            }
                        },
                        else => {},
                    }
                },
                .call => |c| {
                    const dest_o = resolveDestOrigin(f, c.dest, c.dest_origin);
                    if (c.callee == .direct) {
                        const callee_sum = &summaries[c.callee.direct.index()];
                        // Pointee slots project the argument loan, without retaining its wider parent.
                        if (dest_o != .none) {
                            for (callee_sum.ret.items) |slot| {
                                if (slot == .param_deref) {
                                    const d = slot.param_deref;
                                    if (d.param >= c.args.len) continue;
                                    const src = originOfOperand(f, active_origin, c.args[d.param]) orelse continue;
                                    const path = try alloc.alloc(nir.Projection, d.fields.len);
                                    for (path, d.fields) |*proj, field| proj.* = .{ .field = field };
                                    try projects.append(gpa, .{ .src = @backingInt(src), .dest = @backingInt(dest_o), .path = path, .point = stmt.point, .widened = d.widened });
                                } else if (slot == .static_place) {
                                    const id: LoanId = @intCast(loans.items.len);
                                    const result = mod.getFn(c.callee.direct).ret_type;
                                    const exclusive = if (mod.type_arena) |ta| ta.passModeOf(result) == .mut_view else false;
                                    try loans.append(gpa, .{ .id = id, .widened = true, .kind = .{ .concrete = .{
                                        .place = nir.Place.staticVar(slot.static_place),
                                        .borrow_kind = if (exclusive) .exclusive else .shared,
                                        .creation_point = stmt.point,
                                    } } });
                                    try seeds.append(gpa, .{ .origin = @backingInt(dest_o), .loan = id });
                                } else if (originOfArgSlot(f, active_origin, c.args, slot)) |ao| {
                                    try edges.append(gpa, .{ .from = @backingInt(ao), .to = @backingInt(dest_o) });
                                }
                            }
                        }
                        // Apply `flow(f)`: for each (a, b) in flow(f), O[arg(a)] ⊆ content(arg(b))
                        for (callee_sum.flow.items) |pair| {
                            const from_o = originOfArgSlot(f, active_origin, c.args, pair.from);
                            const to_o = contentOriginOfArgSlot(f, c.args, pair.to);
                            if (from_o != null and to_o != null) {
                                try edges.append(gpa, .{ .from = @backingInt(from_o.?), .to = @backingInt(to_o.?) });
                            }
                        }
                    } else if (c.callee == .indirect_param or c.callee == .indirect_local) {
                        // Conservative upper bound for unknown indirect call: all view args may flow to ret
                        if (dest_o != .none) {
                            for (c.args) |arg| {
                                if (originOfOperand(f, active_origin, arg)) |ao| {
                                    try edges.append(gpa, .{ .from = @backingInt(ao), .to = @backingInt(dest_o) });
                                }
                            }
                        }
                    }
                },
                else => {},
            }
        }
    }

    const origin_count = f.origin_var_count + @as(u32, @intFromBool(f.ret_is_view));
    var constraint_csr = try Csr(u32).buildFromEdges(gpa, origin_count, edges.items);
    errdefer constraint_csr.deinit(gpa);

    var scc = try base.tarjanScc(gpa, constraint_csr);
    defer scc.deinit(gpa);
    // Inclusion edges preserve loan identity. Only newly derived loans need substitution in the next round.
    var by_point: std.AutoHashMapUnmanaged(nir.StmtPoint, std.ArrayList(LoanId)) = .empty;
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
            // Step A: unify all origins inside the same SCC (union all into representative, then broadcast)
            const rep = members[0];
            for (members[1..]) |m| _ = origin_mat.orRow(rep, m);
            for (members[1..]) |m| _ = origin_mat.orRow(m, rep);
            // Step B: propagate along outgoing edges to downstream SCCs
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
                const entry = try by_point.getOrPut(alloc, pr.point);
                if (!entry.found_existing) entry.value_ptr.* = .empty;
                const at_point = entry.value_ptr;
                if (at_point.items.len != 0) {
                    // An earlier visit to this point already covers the deeper path.
                    try collectAncestors(gpa, loans.items, parent.id, &ancestors);
                    for (at_point.items) |id| if (ancestors.contains(id)) continue :parents;
                }
                const place = try projectPlace(alloc, parent, if (parent.widened) &.{} else pr.path);
                const kind = pr.kind orelse switch (parent.kind) {
                    .concrete => |c| c.borrow_kind,
                    .pseudo => if (place.root == .local and f.getLocal(place.root.local).pass_mode == .mut_view) nir.BorrowKind.exclusive else .shared,
                };
                const widened = parent.widened or pr.widened;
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
                try loans.append(gpa, .{ .id = id, .widened = widened, .kind = .{ .concrete = .{
                    .place = place,
                    .creation_point = pr.point,
                    .borrow_kind = kind,
                } } });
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
            .static_var => |rs| try static_loan_edges.append(gpa, .{ .from = @backingInt(rs), .to = loan.id }),
        }
    }
    var local_loan_csr = try Csr(LoanId).buildFromEdges(gpa, f.locals.len, local_loan_edges.items);
    errdefer local_loan_csr.deinit(gpa);
    var static_loan_csr = try Csr(LoanId).buildFromEdges(gpa, mod.statics.items.len, static_loan_edges.items);
    errdefer static_loan_csr.deinit(gpa);

    // Extract summary `ret` and `flow` from solved `O[v]`!
    var inferred_ret: std.ArrayList(OriginSlot) = .empty;
    errdefer inferred_ret.deinit(gpa);
    var inferred_flow: std.ArrayList(FlowPair) = .empty;
    errdefer inferred_flow.deinit(gpa);

    for (f.blocks) |blk| {
        const ro = returnOrigin(f, blk.terminator) orelse continue;
        var it = origin_mat.row(ro.index()).iterator();
        while (it.next()) |lid| {
            if (loans.items[lid].slot) |slot| try appendUniqueSlot(gpa, &inferred_ret, slot);
        }
    }

    // Flow pairs: for each `&mut` param `p`, any slot flowing into `content(p)` other than its own `π(*p)`
    for (0..f.param_count) |pi| {
        const pl = f.getLocal(@fromBackingInt(@intCast(@as(u32, @intCast(pi)))));
        if (pl.content_origin_var == .none) continue;
        const self_deref = OriginSlot.pointee(@intCast(pi), &.{});
        var it = origin_mat.row(pl.content_origin_var.index()).iterator();
        while (it.next()) |lid| {
            if (loans.items[lid].slot) |from_slot| {
                if (lid != param_deref_pseudo[pi]) {
                    const pair = FlowPair{ .from = from_slot, .to = self_deref };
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
        .static_loan_csr = static_loan_csr,
        .param_pseudo = param_pseudo,
        .param_deref_pseudo = param_deref_pseudo,
        .inferred_ret = inferred_ret,
        .inferred_flow = inferred_flow,
    };
}

// Moving or reborrowing a mutable view preserves the same writable content slot.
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
        .static_place => null,
    };
}

fn contentOriginOfArgSlot(f: *const nir.NirFn, args: []const nir.Operand, slot: OriginSlot) ?nir.OriginVarId {
    const pi: u16 = switch (slot) {
        .param, .content => |i| i,
        .param_deref => |d| d.param,
        .static_place => return null,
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
            .static_place => |id| nir.Place.staticVar(id),
            .param => |i| .{ .root = .{ .local = @fromBackingInt(i) }, .projs = &.{.deref} },
            .content => |i| .{ .root = .{ .local = @fromBackingInt(i) }, .projs = &.{ .deref, .deref } },
            .param_deref => unreachable,
        },
    };
    if (path.len != 0) place.projs = try std.mem.concat(alloc, nir.Projection, &.{ place.projs, path });
    return place;
}

test "substitute a returned field through a parameter reborrow" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const header = try projectPlace(arena.allocator(), .{ .id = 0, .kind = .{ .pseudo = .{ .param = 1 } } }, &.{.{ .field = 2 }});
    const title = try projectPlace(arena.allocator(), .{ .id = 1, .kind = .{ .concrete = .{ .place = header, .borrow_kind = .shared, .creation_point = 1 } } }, &.{.{ .field = 3 }});
    try std.testing.expect(title.eql(.{ .root = .{ .local = @fromBackingInt(@intCast(1)) }, .projs = &.{ .deref, .{ .field = 2 }, .{ .field = 3 } } }));
}

/// Maps a loan to its OriginSlot if it is valid to escape via return / flow.
/// Returns `null` if the loan borrows a local stack variable (dangling!).
pub fn slotOfLoan(alloc: std.mem.Allocator, f: *const nir.NirFn, loan: Loan) !?OriginSlot {
    return switch (loan.kind) {
        .pseudo => |s| s,
        .concrete => |c| switch (c.place.root) {
            .static_var => |sid| .{ .static_place = sid },
            .local => |lid| blk: {
                const l = f.getLocal(lid);
                if (!l.is_param or !l.is_view or c.place.projs.len == 0) break :blk null;
                if (c.place.projs[0] != .deref) break :blk .{ .param = l.param_index };
                const suffix = c.place.projs[1..];
                if (suffix.len > 0 and suffix[0] == .deref and l.content_origin_var != .none)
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

fn appendUniqueSlot(gpa: std.mem.Allocator, list: *std.ArrayList(OriginSlot), slot: OriginSlot) !void {
    for (list.items) |s| if (s.eql(slot)) return;
    try list.append(gpa, slot);
}

fn appendUniqueFlow(gpa: std.mem.Allocator, list: *std.ArrayList(FlowPair), pair: FlowPair) !void {
    for (list.items) |p| if (p.eql(pair)) return;
    try list.append(gpa, pair);
}
