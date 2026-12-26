const std = @import("std");

pub const SymbolId = enum(u32) {
    empty = 0,
    _,
    pub fn index(self: SymbolId) usize {
        return @backingInt(self);
    }
};

pub const Interner = struct {
    strings: std.ArrayList([]const u8) = .empty,
    map: std.StringHashMapUnmanaged(SymbolId) = .empty,

    pub fn init(gpa: std.mem.Allocator) !Interner {
        var self: Interner = .{};
        errdefer self.deinit(gpa);
        _ = try self.intern(gpa, "");
        return self;
    }

    pub fn deinit(self: *Interner, gpa: std.mem.Allocator) void {
        self.map.deinit(gpa);
        for (self.strings.items) |s| gpa.free(s);
        self.strings.deinit(gpa);
    }

    pub fn intern(self: *Interner, gpa: std.mem.Allocator, text: []const u8) !SymbolId {
        if (self.map.get(text)) |existing| return existing;
        try self.strings.ensureUnusedCapacity(gpa, 1);
        try self.map.ensureUnusedCapacity(gpa, 1);
        const dup = try gpa.dupe(u8, text);
        const id: SymbolId = @fromBackingInt(@intCast(@as(u32, @intCast(self.strings.items.len))));
        self.strings.appendAssumeCapacity(dup);
        self.map.putAssumeCapacityNoClobber(dup, id);
        return id;
    }

    pub fn resolve(self: *const Interner, id: SymbolId) []const u8 {
        return self.strings.items[id.index()];
    }
};

test "Interner deduplicates symbols" {
    const gpa = std.testing.allocator;
    var interner = try Interner.init(gpa);
    defer interner.deinit(gpa);
    const a = try interner.intern(gpa, "longest");
    try std.testing.expectEqual(a, try interner.intern(gpa, "longest"));
    try std.testing.expect(a != try interner.intern(gpa, "head"));
    try std.testing.expectEqualStrings("longest", interner.resolve(a));
    try std.testing.expectEqualStrings("", interner.resolve(.empty));
}
