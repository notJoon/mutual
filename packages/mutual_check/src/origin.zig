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
    kind: LoanKind,
};

pub const OriginResult = struct {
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
/// Builds constraint CSR, condenses SCCs via Tarjan, and propagates `O[v]` bitset ORs
/// in topological order in one pass!
pub fn analyzeOrigin(
    gpa: std.mem.Allocator,
    mod: *const nir.NirModule,
    f: *const nir.NirFn,
    summaries: []const FnSummary,
) !OriginResult {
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
        try loans.append(gpa, .{ .id = lid_dp, .kind = .{ .pseudo = .{ .param_deref = @intCast(pi) } } });
        param_deref_pseudo[pi] = lid_dp;

        const l = f.getLocal(@enumFromInt(@as(u32, @intCast(pi))));
        if (l.origin_var != .none) {
            try seeds.append(gpa, .{ .origin = @intFromEnum(l.origin_var), .loan = lid_p });
        }
        if (l.content_origin_var != .none) {
            try seeds.append(gpa, .{ .origin = @intFromEnum(l.content_origin_var), .loan = lid_dp });
        }
    }

    // Track latest SSA origin for each local (simple mapping for single/multi defs)
    const active_origin = try gpa.alloc(nir.OriginVarId, f.locals.len);
    defer gpa.free(active_origin);
    for (f.locals, 0..) |l, i| active_origin[i] = l.origin_var;

    // Collect loans & inclusion constraints across all blocks and statements
    for (f.blocks) |blk| {
        for (blk.stmts) |stmt| {
            switch (stmt.kind) {
                .assign => |a| {
                    const dest_o = resolveDestOrigin(f, a.dest, a.ssa_origin);
                    // Update active origin for SSA local
                    if (a.dest.root == .local and a.dest.projs.len == 0 and a.ssa_origin != .none) {
                        const dst_l = f.getLocal(a.dest.root.local);
                        if (dst_l.origin_var != .none and a.ssa_origin != dst_l.origin_var) {
                            // Also connect SSA def into local's canonical origin for flow-insensitive merges
                            try edges.append(gpa, .{ .from = @intFromEnum(a.ssa_origin), .to = @intFromEnum(dst_l.origin_var) });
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
                            switch (br.place.root) {
                                .local => |rl| try local_loan_edges.append(gpa, .{ .from = @intFromEnum(rl), .to = lid }),
                                .static_var => |rs| try static_loan_edges.append(gpa, .{ .from = @intFromEnum(rs), .to = lid }),
                            }
                            if (dest_o != .none) {
                                try seeds.append(gpa, .{ .origin = @intFromEnum(dest_o), .loan = lid });
                            }
                            // Rule: `m = &mut x` where x is view-kind -> unify content(m) and O[x] (p. 6 & 9)!
                            if (br.kind == .exclusive and br.place.root == .local and br.place.projs.len == 0) {
                                const xl = f.getLocal(br.place.root.local);
                                if (xl.is_view and xl.origin_var != .none and a.dest.root == .local) {
                                    const ml = f.getLocal(a.dest.root.local);
                                    if (ml.content_origin_var != .none) {
                                        try edges.append(gpa, .{ .from = @intFromEnum(xl.origin_var), .to = @intFromEnum(ml.content_origin_var) });
                                        try edges.append(gpa, .{ .from = @intFromEnum(ml.content_origin_var), .to = @intFromEnum(xl.origin_var) });
                                    }
                                }
                            }
                        },
                        .reborrow => |rb| {
                            // `v = &(*w).f`: new loan ℓ on *w AND {ℓ} ∪ O[w] ⊆ O[v]
                            const lid: LoanId = @intCast(loans.items.len);
                            try loans.append(gpa, .{
                                .id = lid,
                                .kind = .{ .concrete = .{
                                    .place = rb.place,
                                    .borrow_kind = rb.kind,
                                    .creation_point = stmt.point,
                                } },
                            });
                            switch (rb.place.root) {
                                .local => |rl| try local_loan_edges.append(gpa, .{ .from = @intFromEnum(rl), .to = lid }),
                                .static_var => |rs| try static_loan_edges.append(gpa, .{ .from = @intFromEnum(rs), .to = lid }),
                            }
                            if (dest_o != .none) {
                                try seeds.append(gpa, .{ .origin = @intFromEnum(dest_o), .loan = lid });
                                const src_o = active_origin[rb.source_view.index()];
                                if (src_o != .none) {
                                    try edges.append(gpa, .{ .from = @intFromEnum(src_o), .to = @intFromEnum(dest_o) });
                                }
                            }
                        },
                        .use => |op| {
                            if (dest_o != .none) {
                                if (originOfOperand(f, active_origin, op)) |src_o| {
                                    try edges.append(gpa, .{ .from = @intFromEnum(src_o), .to = @intFromEnum(dest_o) });
                                }
                            }
                            // Rule: `*m = w` (m is `&mut` to view-kind) -> `O[w] ⊆ content(m)` (p. 9)!
                            if (a.dest.root == .local and a.dest.projs.len > 0 and a.dest.projs[0] == .deref) {
                                const ml = f.getLocal(a.dest.root.local);
                                if (ml.content_origin_var != .none) {
                                    if (originOfOperand(f, active_origin, op)) |src_o| {
                                        try edges.append(gpa, .{ .from = @intFromEnum(src_o), .to = @intFromEnum(ml.content_origin_var) });
                                    }
                                }
                            }
                        },
                        .aggregate => |ag| {
                            // View struct / closure creation: each field/capture origin ⊆ O[v] (p. 9)
                            if (dest_o != .none) {
                                for (ag.fields) |fld| {
                                    if (originOfOperand(f, active_origin, fld)) |fo| {
                                        try edges.append(gpa, .{ .from = @intFromEnum(fo), .to = @intFromEnum(dest_o) });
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
                        // Apply `ret(f)`: for each slot s in ret(f), O[arg(s)] ⊆ O[r]
                        if (dest_o != .none) {
                            for (callee_sum.ret.items) |slot| {
                                if (originOfArgSlot(f, active_origin, c.args, slot)) |ao| {
                                    try edges.append(gpa, .{ .from = @intFromEnum(ao), .to = @intFromEnum(dest_o) });
                                }
                            }
                        }
                        // Apply `flow(f)`: for each (a, b) in flow(f), O[arg(a)] ⊆ content(arg(b))
                        for (callee_sum.flow.items) |pair| {
                            const from_o = originOfArgSlot(f, active_origin, c.args, pair.from);
                            const to_o = contentOriginOfArgSlot(f, c.args, pair.to);
                            if (from_o != null and to_o != null) {
                                try edges.append(gpa, .{ .from = @intFromEnum(from_o.?), .to = @intFromEnum(to_o.?) });
                            }
                        }
                    } else if (c.callee == .indirect_param or c.callee == .indirect_local) {
                        // Conservative upper bound for unknown indirect call: all view args may flow to ret
                        if (dest_o != .none) {
                            for (c.args) |arg| {
                                if (originOfOperand(f, active_origin, arg)) |ao| {
                                    try edges.append(gpa, .{ .from = @intFromEnum(ao), .to = @intFromEnum(dest_o) });
                                }
                            }
                        }
                    }
                },
                else => {},
            }
        }
    }

    const origin_count = f.origin_var_count;
    const loan_count = loans.items.len;

    var origin_mat = try DenseBitMatrix.initEmpty(gpa, origin_count, loan_count);
    errdefer origin_mat.deinit(gpa);
    for (seeds.items) |sd| {
        if (sd.origin < origin_count and sd.loan < loan_count) {
            origin_mat.set(sd.origin, sd.loan);
        }
    }

    var constraint_csr = try Csr(u32).buildFromEdges(gpa, origin_count, edges.items);
    errdefer constraint_csr.deinit(gpa);

    // Solve `O[v]` by condensing constraint graph to SCCs and propagating bitset OR in topological order!
    // Note: tarjanScc produces sinks first (if u -> v, comp[v] < comp[u]).
    // So iterating components in REVERSE order (comp_count-1 down to 0) visits sources BEFORE destinations!
    if (origin_count > 0 and loan_count > 0) {
        var scc = try base.tarjanScc(gpa, constraint_csr);
        defer scc.deinit(gpa);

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

    // Return origin: union of all `return_val` operands' origins
    for (f.blocks) |blk| {
        if (blk.terminator.kind == .return_val) {
            if (blk.terminator.kind.return_val) |rv| {
                if (originOfOperand(f, active_origin, rv)) |ro| {
                    var it = origin_mat.row(ro.index()).iterator();
                    while (it.next()) |lid| {
                        if (slotOfLoan(f, loans.items[lid])) |slot| {
                            try appendUniqueSlot(gpa, &inferred_ret, slot);
                        }
                    }
                }
            }
        }
    }

    // Flow pairs: for each `&mut` param `p`, any slot flowing into `content(p)` other than its own `π(*p)`
    for (0..f.param_count) |pi| {
        const pl = f.getLocal(@enumFromInt(@as(u32, @intCast(pi))));
        if (pl.content_origin_var == .none) continue;
        const self_deref = OriginSlot{ .param_deref = @intCast(pi) };
        var it = origin_mat.row(pl.content_origin_var.index()).iterator();
        while (it.next()) |lid| {
            if (slotOfLoan(f, loans.items[lid])) |from_slot| {
                if (!from_slot.eql(self_deref)) {
                    const pair = FlowPair{ .from = from_slot, .to = self_deref };
                    try appendUniqueFlow(gpa, &inferred_flow, pair);
                }
            }
        }
    }

    return .{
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
        .param_deref => |pi| blk: {
            if (pi >= args.len) break :blk null;
            const p: nir.Place = switch (args[pi]) {
                .copy => |pl| pl,
                .move => |pl| pl,
                .constant => break :blk null,
            };
            if (p.root == .local) {
                const l = f.getLocal(p.root.local);
                if (l.content_origin_var != .none) break :blk l.content_origin_var;
                if (l.origin_var != .none) break :blk l.origin_var;
            }
            break :blk null;
        },
        .static_place => null,
    };
}

fn contentOriginOfArgSlot(f: *const nir.NirFn, args: []const nir.Operand, slot: OriginSlot) ?nir.OriginVarId {
    const pi: u16 = switch (slot) {
        .param => |i| i,
        .param_deref => |i| i,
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

/// Maps a loan to its OriginSlot if it is valid to escape via return / flow.
/// Returns `null` if the loan borrows a local stack variable (dangling!).
pub fn slotOfLoan(f: *const nir.NirFn, loan: Loan) ?OriginSlot {
    return switch (loan.kind) {
        .pseudo => |s| s,
        .concrete => |c| switch (c.place.root) {
            .static_var => |sid| .{ .static_place = sid },
            .local => |lid| blk: {
                const l = f.getLocal(lid);
                // Borrowing a parameter's dereferenced/indexed/field content (e.g. `&v[0]` or `&(*self).s`)
                // is rooted at the parameter!
                if (l.is_param and l.is_view) {
                    if (c.place.projs.len > 0) {
                        if (c.place.projs[0] == .deref) break :blk .{ .param_deref = l.param_index };
                        break :blk .{ .param = l.param_index };
                    }
                }
                // Borrowing a local stack variable directly -> CANNOT escape!
                break :blk null;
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
