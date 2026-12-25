const std = @import("std");

pub const SymbolId = enum(u32) {
    empty = 0,
    _,

    pub fn index(self: SymbolId) usize {
        return @intFromEnum(self);
    }
};

pub const Interner = struct {
    strings: std.ArrayList([]const u8) = .empty,
    map: std.StringHashMapUnmanaged(SymbolId) = .empty,

    pub fn init(gpa: std.mem.Allocator) !Interner {
        var self: Interner = .{};
        errdefer self.deinit(gpa);
        const empty_dup = try gpa.dupe(u8, "");
        try self.strings.append(gpa, empty_dup);
        try self.map.put(gpa, empty_dup, .empty);
        return self;
    }

    pub fn deinit(self: *Interner, gpa: std.mem.Allocator) void {
        self.map.deinit(gpa);
        for (self.strings.items) |s| gpa.free(s);
        self.strings.deinit(gpa);
    }

    pub fn intern(self: *Interner, gpa: std.mem.Allocator, text: []const u8) !SymbolId {
        if (self.map.get(text)) |existing| return existing;
        const dup = try gpa.dupe(u8, text);
        errdefer gpa.free(dup);
        const id: SymbolId = @enumFromInt(@as(u32, @intCast(self.strings.items.len)));
        try self.strings.append(gpa, dup);
        try self.map.put(gpa, dup, id);
        return id;
    }

    pub fn lookup(self: *const Interner, text: []const u8) ?SymbolId {
        return self.map.get(text);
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
    const b = try interner.intern(gpa, "longest");
    const c = try interner.intern(gpa, "head");
    try std.testing.expectEqual(a, b);
    try std.testing.expect(a != c);
    try std.testing.expectEqualStrings("longest", interner.resolve(a));
    try std.testing.expectEqualStrings("", interner.resolve(.empty));
}
