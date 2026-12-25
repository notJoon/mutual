const std = @import("std");

pub const FileId = enum(u32) {
    none = std.math.maxInt(u32),
    _,

    pub fn index(self: FileId) usize {
        return @intFromEnum(self);
    }
};

pub const Span = struct {
    file: FileId = .none,
    start: u32 = 0,
    end: u32 = 0,

    pub const dummy: Span = .{ .file = .none, .start = 0, .end = 0 };

    pub fn merge(a: Span, b: Span) Span {
        if (a.file == .none) return b;
        if (b.file == .none) return a;
        return .{
            .file = a.file,
            .start = @min(a.start, b.start),
            .end = @max(a.end, b.end),
        };
    }
};

pub const LineCol = struct {
    line: u32,
    col: u32,
};

pub const SourceFile = struct {
    id: FileId,
    path: []const u8,
    source: []const u8,
    line_starts: []u32,

    pub fn deinit(self: *SourceFile, gpa: std.mem.Allocator) void {
        gpa.free(self.path);
        gpa.free(self.source);
        gpa.free(self.line_starts);
    }

    pub fn lineCol(self: SourceFile, offset: u32) LineCol {
        var lo: usize = 0;
        var hi: usize = self.line_starts.len;
        while (lo + 1 < hi) {
            const mid = lo + (hi - lo) / 2;
            if (self.line_starts[mid] <= offset) {
                lo = mid;
            } else {
                hi = mid;
            }
        }
        const start = self.line_starts[lo];
        return .{
            .line = @intCast(lo + 1),
            .col = @intCast(offset - start + 1),
        };
    }
};

pub const SourceMap = struct {
    files: std.ArrayList(SourceFile) = .empty,

    pub fn deinit(self: *SourceMap, gpa: std.mem.Allocator) void {
        for (self.files.items) |*f| f.deinit(gpa);
        self.files.deinit(gpa);
    }

    pub fn addFile(self: *SourceMap, gpa: std.mem.Allocator, path: []const u8, source: []const u8) !FileId {
        const id: FileId = @enumFromInt(@as(u32, @intCast(self.files.items.len)));
        const path_copy = try gpa.dupe(u8, path);
        errdefer gpa.free(path_copy);
        const src_copy = try gpa.dupe(u8, source);
        errdefer gpa.free(src_copy);

        var line_starts: std.ArrayList(u32) = .empty;
        errdefer line_starts.deinit(gpa);
        try line_starts.append(gpa, 0);
        for (src_copy, 0..) |ch, i| {
            if (ch == '\n' and i + 1 <= src_copy.len) {
                try line_starts.append(gpa, @intCast(i + 1));
            }
        }
        const starts_slice = try line_starts.toOwnedSlice(gpa);
        try self.files.append(gpa, .{
            .id = id,
            .path = path_copy,
            .source = src_copy,
            .line_starts = starts_slice,
        });
        return id;
    }

    pub fn get(self: *const SourceMap, id: FileId) ?*const SourceFile {
        if (id == .none) return null;
        const idx = id.index();
        if (idx >= self.files.items.len) return null;
        return &self.files.items[idx];
    }
};

test "SourceMap lineCol lookup" {
    const gpa = std.testing.allocator;
    var sm: SourceMap = .{};
    defer sm.deinit(gpa);

    const fid = try sm.addFile(gpa, "test.mt", "fn main() {\n    let x = 1;\n}\n");
    const file = sm.get(fid).?;
    try std.testing.expectEqual(LineCol{ .line = 1, .col = 1 }, file.lineCol(0));
    try std.testing.expectEqual(LineCol{ .line = 2, .col = 5 }, file.lineCol(16));
}
