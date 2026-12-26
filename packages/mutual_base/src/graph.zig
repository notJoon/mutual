const std = @import("std");
const Csr = @import("csr.zig").Csr;

const Frame = struct { v: u32, ei: u32 = 0 };

pub const SccResult = struct {
    comp_of: []u32,
    components: Csr(u32),

    pub fn compCount(self: SccResult) usize {
        return self.components.nodeCount();
    }

    pub fn deinit(self: *SccResult, gpa: std.mem.Allocator) void {
        gpa.free(self.comp_of);
        self.components.deinit(gpa);
    }
};

/// Iterative Tarjan SCC in bottom-up topological order (sinks/callees first).
pub fn tarjanScc(gpa: std.mem.Allocator, succ: Csr(u32)) !SccResult {
    const n = succ.nodeCount();
    const undef: u32 = std.math.maxInt(u32);
    const idx = try gpa.alloc(u32, n);
    defer gpa.free(idx);
    @memset(idx, undef);
    const low = try gpa.alloc(u32, n);
    defer gpa.free(low);
    const on_stack = try gpa.alloc(bool, n);
    defer gpa.free(on_stack);
    @memset(on_stack, false);
    const comp_of = try gpa.alloc(u32, n);
    errdefer gpa.free(comp_of);
    @memset(comp_of, undef);

    var tstack: std.ArrayList(u32) = .empty;
    defer tstack.deinit(gpa);
    var cstack: std.ArrayList(Frame) = .empty;
    defer cstack.deinit(gpa);
    var comp_edges: std.ArrayList(Csr(u32).Edge) = .empty;
    defer comp_edges.deinit(gpa);

    var next_idx: u32 = 0;
    var next_comp: u32 = 0;
    for (0..n) |r| {
        const root: u32 = @intCast(r);
        if (idx[root] != undef) continue;
        idx[root] = next_idx;
        low[root] = next_idx;
        next_idx += 1;
        on_stack[root] = true;
        try tstack.append(gpa, root);
        try cstack.append(gpa, .{ .v = root });

        while (cstack.items.len > 0) {
            const top = &cstack.items[cstack.items.len - 1];
            const adj = succ.slice(top.v);
            if (top.ei < adj.len) {
                const w = adj[top.ei];
                top.ei += 1;
                if (idx[w] == undef) {
                    idx[w] = next_idx;
                    low[w] = next_idx;
                    next_idx += 1;
                    on_stack[w] = true;
                    try tstack.append(gpa, w);
                    try cstack.append(gpa, .{ .v = w });
                } else if (on_stack[w]) {
                    low[top.v] = @min(low[top.v], idx[w]);
                }
            } else {
                const v = cstack.pop().?.v;
                if (cstack.items.len > 0) {
                    const p = cstack.items[cstack.items.len - 1].v;
                    low[p] = @min(low[p], low[v]);
                }
                if (low[v] == idx[v]) {
                    const cid = next_comp;
                    next_comp += 1;
                    while (true) {
                        const w = tstack.pop().?;
                        on_stack[w] = false;
                        comp_of[w] = cid;
                        try comp_edges.append(gpa, .{ .from = cid, .to = w });
                        if (w == v) break;
                    }
                }
            }
        }
    }
    return .{ .comp_of = comp_of, .components = try Csr(u32).buildFromEdges(gpa, next_comp, comp_edges.items) };
}

pub const RpoResult = struct {
    rpo_order: []u32,
    old_to_rpo: []?u32,

    pub fn deinit(self: *RpoResult, gpa: std.mem.Allocator) void {
        gpa.free(self.rpo_order);
        gpa.free(self.old_to_rpo);
    }
};

pub fn computeRpo(gpa: std.mem.Allocator, entry: u32, succ: Csr(u32)) !RpoResult {
    const n = succ.nodeCount();
    const visited = try gpa.alloc(bool, n);
    defer gpa.free(visited);
    @memset(visited, false);
    var post: std.ArrayList(u32) = .empty;
    defer post.deinit(gpa);
    var stack: std.ArrayList(Frame) = .empty;
    defer stack.deinit(gpa);

    if (entry < n) {
        visited[entry] = true;
        try stack.append(gpa, .{ .v = entry });
        while (stack.items.len > 0) {
            const top = &stack.items[stack.items.len - 1];
            const adj = succ.slice(top.v);
            if (top.ei < adj.len) {
                const w = adj[top.ei];
                top.ei += 1;
                if (!visited[w]) {
                    visited[w] = true;
                    try stack.append(gpa, .{ .v = w });
                }
            } else {
                try post.append(gpa, stack.pop().?.v);
            }
        }
    }

    const rpo_order = try gpa.alloc(u32, post.items.len);
    errdefer gpa.free(rpo_order);
    const old_to_rpo = try gpa.alloc(?u32, n);
    errdefer gpa.free(old_to_rpo);
    @memset(old_to_rpo, null);
    for (post.items, 0..) |blk, i| {
        const r = post.items.len - 1 - i;
        rpo_order[r] = blk;
        old_to_rpo[blk] = @intCast(r);
    }
    return .{ .rpo_order = rpo_order, .old_to_rpo = old_to_rpo };
}

test "tarjanScc returns bottom-up topological order" {
    const gpa = std.testing.allocator;
    var csr = try Csr(u32).buildFromEdges(gpa, 4, &.{ .{ .from = 0, .to = 1 }, .{ .from = 1, .to = 2 }, .{ .from = 2, .to = 1 }, .{ .from = 2, .to = 3 } });
    defer csr.deinit(gpa);
    var scc = try tarjanScc(gpa, csr);
    defer scc.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 3), scc.compCount());
    try std.testing.expect(scc.comp_of[3] < scc.comp_of[1] and scc.comp_of[1] == scc.comp_of[2] and scc.comp_of[1] < scc.comp_of[0]);
}

test "computeRpo orders diamond CFG properly" {
    const gpa = std.testing.allocator;
    var csr = try Csr(u32).buildFromEdges(gpa, 5, &.{ .{ .from = 0, .to = 1 }, .{ .from = 0, .to = 2 }, .{ .from = 1, .to = 3 }, .{ .from = 2, .to = 3 } });
    defer csr.deinit(gpa);
    var rpo = try computeRpo(gpa, 0, csr);
    defer rpo.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 4), rpo.rpo_order.len);
    try std.testing.expectEqual(@as(u32, 0), rpo.rpo_order[0]);
    try std.testing.expectEqual(@as(u32, 3), rpo.rpo_order[3]);
    try std.testing.expectEqual(@as(?u32, null), rpo.old_to_rpo[4]);
}
