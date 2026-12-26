const std = @import("std");

/// Dynamically-sized dense bitset backed by 64-bit words.
pub const BitSet = struct {
    bit_len: usize = 0,
    words: []u64 = &.{},

    pub fn initEmpty(gpa: std.mem.Allocator, bit_len: usize) !BitSet {
        const words = try gpa.alloc(u64, wordCount(bit_len));
        @memset(words, 0);
        return .{ .bit_len = bit_len, .words = words };
    }

    pub fn initFull(gpa: std.mem.Allocator, bit_len: usize) !BitSet {
        var bs = try initEmpty(gpa, bit_len);
        bs.setAll();
        return bs;
    }

    pub fn deinit(self: *BitSet, gpa: std.mem.Allocator) void {
        if (self.words.len > 0) gpa.free(self.words);
        self.* = .{};
    }

    pub fn wordCount(bit_len: usize) usize {
        return (bit_len + 63) / 64;
    }

    pub fn set(self: *BitSet, idx: usize) void {
        std.debug.assert(idx < self.bit_len);
        self.words[idx >> 6] |= @as(u64, 1) << @as(u6, @intCast(idx & 63));
    }

    pub fn unset(self: *BitSet, idx: usize) void {
        std.debug.assert(idx < self.bit_len);
        self.words[idx >> 6] &= ~(@as(u64, 1) << @as(u6, @intCast(idx & 63)));
    }

    pub fn isSet(self: BitSet, idx: usize) bool {
        return idx < self.bit_len and (self.words[idx >> 6] & (@as(u64, 1) << @as(u6, @intCast(idx & 63)))) != 0;
    }

    pub fn clearAll(self: *BitSet) void {
        @memset(self.words, 0);
    }

    pub fn setAll(self: *BitSet) void {
        @memset(self.words, ~@as(u64, 0));
        const rem = self.bit_len & 63;
        if (rem != 0 and self.words.len > 0) self.words[self.words.len - 1] &= (@as(u64, 1) << @as(u6, @intCast(rem))) - 1;
    }

    inline fn bitOp(self: *BitSet, other: BitSet, comptime is_or: bool) bool {
        std.debug.assert(self.words.len == other.words.len);
        var changed = false;
        for (self.words, other.words) |*dst, src| {
            const next = if (is_or) dst.* | src else dst.* & src;
            if (next != dst.*) {
                dst.* = next;
                changed = true;
            }
        }
        return changed;
    }

    pub fn unionWith(self: *BitSet, other: BitSet) bool {
        return self.bitOp(other, true);
    }

    pub fn intersectWith(self: *BitSet, other: BitSet) bool {
        return self.bitOp(other, false);
    }

    pub fn eql(self: BitSet, other: BitSet) bool {
        return self.bit_len == other.bit_len and std.mem.eql(u64, self.words, other.words);
    }

    pub fn copyFrom(self: *BitSet, other: BitSet) void {
        std.debug.assert(self.words.len == other.words.len);
        @memcpy(self.words, other.words);
    }

    pub fn count(self: BitSet) usize {
        var n: usize = 0;
        for (self.words) |w| n += @popCount(w);
        return n;
    }

    pub const Iterator = struct {
        words: []const u64,
        word_idx: usize = 0,
        cur_word: u64 = 0,

        pub fn next(self: *Iterator) ?usize {
            while (self.cur_word == 0) {
                if (self.word_idx >= self.words.len) return null;
                self.cur_word = self.words[self.word_idx];
                self.word_idx += 1;
            }
            const tz = @ctz(self.cur_word);
            self.cur_word &= self.cur_word - 1;
            return (self.word_idx - 1) * 64 + tz;
        }
    };

    pub fn iterator(self: BitSet) Iterator {
        return .{ .words = self.words };
    }
};

/// Dense `rows x cols` bit matrix stored contiguously in row-major 64-bit words.
pub const DenseBitMatrix = struct {
    rows: usize = 0,
    cols: usize = 0,
    words_per_row: usize = 0,
    data: []u64 = &.{},

    pub fn initEmpty(gpa: std.mem.Allocator, rows: usize, cols: usize) !DenseBitMatrix {
        const wpr = BitSet.wordCount(cols);
        const data = try gpa.alloc(u64, rows * wpr);
        @memset(data, 0);
        return .{ .rows = rows, .cols = cols, .words_per_row = wpr, .data = data };
    }

    pub fn initFull(gpa: std.mem.Allocator, rows: usize, cols: usize) !DenseBitMatrix {
        var m = try initEmpty(gpa, rows, cols);
        for (0..rows) |r| {
            var bs = m.rowMut(r);
            bs.setAll();
        }
        return m;
    }

    pub fn deinit(self: *DenseBitMatrix, gpa: std.mem.Allocator) void {
        if (self.data.len > 0) gpa.free(self.data);
        self.* = .{};
    }

    pub fn row(self: *const DenseBitMatrix, r: usize) BitSet {
        std.debug.assert(r < self.rows);
        const start = r * self.words_per_row;
        return .{ .bit_len = self.cols, .words = self.data[start .. start + self.words_per_row] };
    }

    pub fn rowMut(self: *DenseBitMatrix, r: usize) BitSet {
        return self.row(r);
    }

    pub fn set(self: *DenseBitMatrix, r: usize, c: usize) void {
        var bs = self.rowMut(r);
        bs.set(c);
    }

    pub fn isSet(self: *const DenseBitMatrix, r: usize, c: usize) bool {
        return self.row(r).isSet(c);
    }

    pub fn orRow(self: *DenseBitMatrix, dst: usize, src: usize) bool {
        var d = self.rowMut(dst);
        return d.unionWith(self.row(src));
    }
};

test "BitSet and DenseBitMatrix operations" {
    const gpa = std.testing.allocator;
    var mat = try DenseBitMatrix.initEmpty(gpa, 3, 130);
    defer mat.deinit(gpa);
    mat.set(0, 1);
    mat.set(0, 129);
    mat.set(1, 64);
    try std.testing.expect(mat.orRow(1, 0));
    try std.testing.expect(!mat.orRow(1, 0));
    try std.testing.expect(mat.isSet(1, 1) and mat.isSet(1, 64) and mat.isSet(1, 129));
    try std.testing.expectEqual(@as(usize, 3), mat.row(1).count());
    var it = mat.row(1).iterator();
    try std.testing.expectEqual(@as(?usize, 1), it.next());
    try std.testing.expectEqual(@as(?usize, 64), it.next());
    try std.testing.expectEqual(@as(?usize, 129), it.next());
    try std.testing.expectEqual(@as(?usize, null), it.next());
}
