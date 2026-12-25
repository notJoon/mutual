const std = @import("std");
const csr_mod = @import("csr.zig");
const Csr = csr_mod.Csr;

pub const SccResult = struct {
    /// Component id for each node. Component IDs are assigned in bottom-up topological order
    /// (if u -> v is an edge across components, comp_of[v] < comp_of[u]).
    /// Thus iterating comp 0..comp_count processes callees/sinks first!
    comp_of: []u32,
    /// CSR mapping component id -> member node ids.
    components: Csr(u32),

    pub fn compCount(self: SccResult) usize {
        return self.components.nodeCount();
    }

    pub fn deinit(self: *SccResult, gpa: std.mem.Allocator) void {
        gpa.free(self.comp_of);
        self.components.deinit(gpa);
    }
};

/// Iterative Tarjan's Strongly Connected Components algorithm on a CSR graph.
/// Produces SCCs in bottom-up topological order (sinks/callees first).
pub fn tarjanScc(gpa: std.mem.Allocator, succ: Csr(u32)) !SccResult {
    const n = succ.nodeCount();
    const undef: u32 = std.math.maxInt(u32);

    const index_arr = try gpa.alloc(u32, n);
    defer gpa.free(index_arr);
    @memset(index_arr, undef);

    const lowlink = try gpa.alloc(u32, n);
    defer gpa.free(lowlink);
    @memset(lowlink, undef);

    const on_stack = try gpa.alloc(bool, n);
    defer gpa.free(on_stack);
    @memset(on_stack, false);

    const comp_of = try gpa.alloc(u32, n);
    errdefer gpa.free(comp_of);
    @memset(comp_of, undef);

    var tarjan_stack: std.ArrayList(u32) = .empty;
    defer tarjan_stack.deinit(gpa);

    const Frame = struct {
        v: u32,
        edge_idx: u32,
    };
    var call_stack: std.ArrayList(Frame) = .empty;
    defer call_stack.deinit(gpa);

    var comp_edges: std.ArrayList(Csr(u32).Edge) = .empty;
    defer comp_edges.deinit(gpa);

    var next_index: u32 = 0;
    var next_comp: u32 = 0;

    for (0..n) |root_usize| {
        const root: u32 = @intCast(root_usize);
        if (index_arr[root] != undef) continue;

        index_arr[root] = next_index;
        lowlink[root] = next_index;
        next_index += 1;
        try tarjan_stack.append(gpa, root);
        on_stack[root] = true;
        try call_stack.append(gpa, .{ .v = root, .edge_idx = 0 });

        while (call_stack.items.len > 0) {
            const top_idx = call_stack.items.len - 1;
            const v = call_stack.items[top_idx].v;
            const adj = succ.slice(v);
            const ei = call_stack.items[top_idx].edge_idx;

            if (ei < adj.len) {
                call_stack.items[top_idx].edge_idx = ei + 1;
                const w = adj[ei];
                if (index_arr[w] == undef) {
                    index_arr[w] = next_index;
                    lowlink[w] = next_index;
                    next_index += 1;
                    try tarjan_stack.append(gpa, w);
                    on_stack[w] = true;
                    try call_stack.append(gpa, .{ .v = w, .edge_idx = 0 });
                } else if (on_stack[w]) {
                    lowlink[v] = @min(lowlink[v], index_arr[w]);
                }
            } else {
                _ = call_stack.pop();
                if (call_stack.items.len > 0) {
                    const parent = call_stack.items[call_stack.items.len - 1].v;
                    lowlink[parent] = @min(lowlink[parent], lowlink[v]);
                }
                if (lowlink[v] == index_arr[v]) {
                    const cid = next_comp;
                    next_comp += 1;
                    while (true) {
                        const w = tarjan_stack.pop().?;
                        on_stack[w] = false;
                        comp_of[w] = cid;
                        try comp_edges.append(gpa, .{ .from = cid, .to = w });
                        if (w == v) break;
                    }
                }
            }
        }
    }

    const components = try Csr(u32).buildFromEdges(gpa, next_comp, comp_edges.items);
    return .{
        .comp_of = comp_of,
        .components = components,
    };
}

pub const RpoResult = struct {
    /// Original block IDs in Reverse Post-Order.
    rpo_order: []u32,
    /// Map from original block ID -> new RPO index (null if unreachable from entry).
    old_to_rpo: []?u32,

    pub fn deinit(self: *RpoResult, gpa: std.mem.Allocator) void {
        gpa.free(self.rpo_order);
        gpa.free(self.old_to_rpo);
    }
};

/// Iterative DFS Reverse Post-Order computation from `entry`.
pub fn computeRpo(gpa: std.mem.Allocator, entry: u32, succ: Csr(u32)) !RpoResult {
    const n = succ.nodeCount();
    const visited = try gpa.alloc(bool, n);
    defer gpa.free(visited);
    @memset(visited, false);

    var postorder: std.ArrayList(u32) = .empty;
    defer postorder.deinit(gpa);

    const Frame = struct {
        v: u32,
        edge_idx: u32,
    };
    var stack: std.ArrayList(Frame) = .empty;
    defer stack.deinit(gpa);

    if (n > 0 and entry < n) {
        visited[entry] = true;
        try stack.append(gpa, .{ .v = entry, .edge_idx = 0 });
        while (stack.items.len > 0) {
            const top_idx = stack.items.len - 1;
            const v = stack.items[top_idx].v;
            const adj = succ.slice(v);
            const ei = stack.items[top_idx].edge_idx;
            if (ei < adj.len) {
                stack.items[top_idx].edge_idx = ei + 1;
                const w = adj[ei];
                if (!visited[w]) {
                    visited[w] = true;
                    try stack.append(gpa, .{ .v = w, .edge_idx = 0 });
                }
            } else {
                _ = stack.pop();
                try postorder.append(gpa, v);
            }
        }
    }

    const rpo_order = try gpa.alloc(u32, postorder.items.len);
    errdefer gpa.free(rpo_order);
    const old_to_rpo = try gpa.alloc(?u32, n);
    errdefer gpa.free(old_to_rpo);
    @memset(old_to_rpo, null);

    for (postorder.items, 0..) |blk, i| {
        const rpo_idx = postorder.items.len - 1 - i;
        rpo_order[rpo_idx] = blk;
        old_to_rpo[blk] = @intCast(rpo_idx);
    }

    return .{
        .rpo_order = rpo_order,
        .old_to_rpo = old_to_rpo,
    };
}

test "tarjanScc returns bottom-up topological order" {
    const gpa = std.testing.allocator;
    // 0 -> 1 -> 2 -> 1 (cycle {1,2}), 2 -> 3 (sink)
    const edges = [_]Csr(u32).Edge{
        .{ .from = 0, .to = 1 },
        .{ .from = 1, .to = 2 },
        .{ .from = 2, .to = 1 },
        .{ .from = 2, .to = 3 },
    };
    var csr = try Csr(u32).buildFromEdges(gpa, 4, &edges);
    defer csr.deinit(gpa);

    var scc = try tarjanScc(gpa, csr);
    defer scc.deinit(gpa);

    try std.testing.expectEqual(@as(usize, 3), scc.compCount());
    // Sink 3 must come before cycle {1,2}, which must come before 0.
    try std.testing.expect(scc.comp_of[3] < scc.comp_of[1]);
    try std.testing.expectEqual(scc.comp_of[1], scc.comp_of[2]);
    try std.testing.expect(scc.comp_of[1] < scc.comp_of[0]);
}

test "computeRpo orders diamond CFG properly" {
    const gpa = std.testing.allocator;
    // 0 -> 1, 0 -> 2, 1 -> 3, 2 -> 3, 4 (unreachable)
    const edges = [_]Csr(u32).Edge{
        .{ .from = 0, .to = 1 },
        .{ .from = 0, .to = 2 },
        .{ .from = 1, .to = 3 },
        .{ .from = 2, .to = 3 },
    };
    var csr = try Csr(u32).buildFromEdges(gpa, 5, &edges);
    defer csr.deinit(gpa);

    var rpo = try computeRpo(gpa, 0, csr);
    defer rpo.deinit(gpa);

    try std.testing.expectEqual(@as(usize, 4), rpo.rpo_order.len);
    try std.testing.expectEqual(@as(u32, 0), rpo.rpo_order[0]);
    try std.testing.expectEqual(@as(u32, 3), rpo.rpo_order[3]);
    try std.testing.expectEqual(@as(?u32, null), rpo.old_to_rpo[4]);
}
