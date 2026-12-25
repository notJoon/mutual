const std = @import("std");

/// Compressed Sparse Row (CSR) adjacency / index table.
/// Matches the design spec's CSR representation for CFG succ/pred, origin constraints,
/// loan index per root place, and module call graph.
pub fn Csr(comptime T: type) type {
    return struct {
        const Self = @This();

        /// Length = node_count + 1. Row `u` spans `targets[offsets[u]..offsets[u+1]]`.
        offsets: []u32 = &.{},
        targets: []T = &.{},

        pub fn empty(gpa: std.mem.Allocator, node_count: usize) !Self {
            const offsets = try gpa.alloc(u32, node_count + 1);
            @memset(offsets, 0);
            return .{ .offsets = offsets, .targets = &.{} };
        }

        pub fn deinit(self: *Self, gpa: std.mem.Allocator) void {
            if (self.offsets.len > 0) gpa.free(self.offsets);
            if (self.targets.len > 0) gpa.free(self.targets);
            self.* = .{};
        }

        pub fn nodeCount(self: Self) usize {
            return if (self.offsets.len == 0) 0 else self.offsets.len - 1;
        }

        pub fn slice(self: Self, node: usize) []const T {
            const start = self.offsets[node];
            const end = self.offsets[node + 1];
            return self.targets[start..end];
        }

        pub const Edge = struct {
            from: u32,
            to: T,
        };

        pub fn buildFromEdges(gpa: std.mem.Allocator, node_count: usize, edges: []const Edge) !Self {
            const offsets = try gpa.alloc(u32, node_count + 1);
            errdefer gpa.free(offsets);
            @memset(offsets, 0);

            for (edges) |e| {
                std.debug.assert(e.from < node_count);
                offsets[e.from + 1] += 1;
            }
            for (1..node_count + 1) |i| {
                offsets[i] += offsets[i - 1];
            }

            const total = offsets[node_count];
            const targets = try gpa.alloc(T, total);
            errdefer gpa.free(targets);

            const cursor = try gpa.dupe(u32, offsets[0..node_count]);
            defer gpa.free(cursor);

            for (edges) |e| {
                const pos = cursor[e.from];
                targets[pos] = e.to;
                cursor[e.from] = pos + 1;
            }

            return .{ .offsets = offsets, .targets = targets };
        }
    };
}

test "Csr builds and slices adjacency lists" {
    const gpa = std.testing.allocator;
    const edges = [_]Csr(u32).Edge{
        .{ .from = 0, .to = 2 },
        .{ .from = 0, .to = 1 },
        .{ .from = 2, .to = 3 },
    };
    var csr = try Csr(u32).buildFromEdges(gpa, 4, &edges);
    defer csr.deinit(gpa);

    try std.testing.expectEqualSlices(u32, &.{ 2, 1 }, csr.slice(0));
    try std.testing.expectEqualSlices(u32, &.{}, csr.slice(1));
    try std.testing.expectEqualSlices(u32, &.{3}, csr.slice(2));
    try std.testing.expectEqualSlices(u32, &.{}, csr.slice(3));
}
