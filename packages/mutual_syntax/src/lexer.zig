const std = @import("std");
const base = @import("mutual_base");
const tok = @import("token.zig");

const Token = tok.Token;
const TokenKind = tok.TokenKind;

pub const Lexer = struct {
    file: base.FileId,
    source: []const u8,
    pos: usize = 0,

    pub fn init(file: base.FileId, source: []const u8) Lexer {
        return .{ .file = file, .source = source };
    }

    pub fn tokenizeAll(self: *Lexer, gpa: std.mem.Allocator) ![]Token {
        var list: std.ArrayList(Token) = .empty;
        errdefer list.deinit(gpa);
        var delims: std.ArrayList(TokenKind) = .empty;
        defer delims.deinit(gpa);
        while (true) {
            const t = self.next();
            if (list.getLastOrNull()) |prev| {
                const in_block = delims.getLastOrNull() == null or delims.getLast() == .l_brace;
                const prev_ends = endsStmt(prev.kind);
                if (in_block and prev_ends and startsStmt(t.kind)) {
                    if (std.mem.indexOfScalar(u8, self.source[prev.span.end..t.span.start], '\n')) |off| {
                        const s = prev.span.end + @as(u32, @intCast(off));
                        try list.append(gpa, .{ .kind = .semi, .span = .{ .file = self.file, .start = s, .end = s + 1 }, .implicit = true });
                    }
                }
            }
            switch (t.kind) {
                .l_paren, .l_bracket, .l_brace => try delims.append(gpa, t.kind),
                .r_paren, .r_bracket, .r_brace => _ = delims.pop(),
                else => {},
            }
            try list.append(gpa, t);
            if (t.kind == .eof) break;
        }
        return list.toOwnedSlice(gpa);
    }

    fn startsKwStmt(k: TokenKind) bool {
        return switch (k) {
            .kw_fn, .kw_pub, .kw_extern, .kw_struct, .kw_enum, .kw_copy, .kw_view, .kw_linear, .kw_pinned, .kw_impl, .kw_trait, .kw_instance, .kw_alias, .kw_static, .kw_use, .kw_return, .kw_break, .kw_continue, .kw_become, .kw_if, .kw_match, .kw_while, .kw_loop, .kw_for, .kw_mut, .kw_unsafe, .at => true,
            else => false,
        };
    }

    fn endsStmt(k: TokenKind) bool {
        return switch (k) {
            .ident, .int_lit, .float_lit, .string_lit, .char_lit, .kw_true, .kw_false, .kw_return, .kw_continue, .kw_break, .question, .r_paren, .r_bracket, .r_brace, .gt, .shr => true,
            else => false,
        };
    }

    fn startsStmt(k: TokenKind) bool {
        return k == .l_brace or startsKwStmt(k) or switch (k) {
            .ident, .int_lit, .float_lit, .string_lit, .char_lit, .l_paren, .l_bracket, .amp, .star, .minus, .kw_true, .kw_false, .kw_move, .kw_not => true,
            else => false,
        };
    }

    pub fn next(self: *Lexer) Token {
        while (self.pos < self.source.len) {
            const c = self.source[self.pos];
            if (c == ' ' or c == '\t' or c == '\r' or c == '\n') {
                self.pos += 1;
            } else if (c == '-' and self.pos + 1 < self.source.len and self.source[self.pos + 1] == '-') {
                self.pos += 2;
                while (self.pos < self.source.len and self.source[self.pos] != '\n') self.pos += 1;
            } else break;
        }
        const start = self.pos;
        if (start >= self.source.len) return self.make(.eof, start);
        const ch = self.source[self.pos];
        self.pos += 1;

        if (std.ascii.isAlphabetic(ch) or ch == '_') {
            while (self.pos < self.source.len and (std.ascii.isAlphanumeric(self.source[self.pos]) or self.source[self.pos] == '_')) self.pos += 1;
            return self.make(tok.keywordLookup(self.source[start..self.pos]) orelse .ident, start);
        }
        if (std.ascii.isDigit(ch)) {
            if (ch == '0' and self.pos < self.source.len and (self.source[self.pos] == 'x' or self.source[self.pos] == 'X')) {
                self.pos += 1;
                while (self.pos < self.source.len and (std.ascii.isHex(self.source[self.pos]) or self.source[self.pos] == '_')) self.pos += 1;
            } else if (ch == '0' and self.pos < self.source.len and (self.source[self.pos] == 'b' or self.source[self.pos] == 'B')) {
                self.pos += 1;
                while (self.pos < self.source.len and (self.source[self.pos] == '0' or self.source[self.pos] == '1' or self.source[self.pos] == '_')) self.pos += 1;
            } else {
                while (self.pos < self.source.len and (std.ascii.isDigit(self.source[self.pos]) or self.source[self.pos] == '_')) self.pos += 1;
                if (self.pos + 1 < self.source.len and self.source[self.pos] == '.' and std.ascii.isDigit(self.source[self.pos + 1])) {
                    self.pos += 1;
                    while (self.pos < self.source.len and std.ascii.isDigit(self.source[self.pos])) self.pos += 1;
                    return self.make(.float_lit, start);
                }
            }
            return self.make(.int_lit, start);
        }
        if (ch == '"' or ch == '\'') {
            var count: usize = 0;
            while (self.pos < self.source.len) : (count += 1) {
                if (self.matchChar(ch)) return self.make(if (ch == '"') .string_lit else if (count == 1) .char_lit else .invalid, start);
                if (self.matchChar('\\')) {
                    if (self.pos == self.source.len or std.mem.indexOfScalar(u8, "ntr0\\\"'", self.source[self.pos]) == null) break;
                    self.pos += 1;
                } else {
                    const c = self.source[self.pos];
                    if (ch == '\'' and (c == '\n' or c == '\r')) break;
                    const n = std.unicode.utf8ByteSequenceLength(c) catch break;
                    if (self.pos + n > self.source.len) break;
                    _ = std.unicode.utf8Decode(self.source[self.pos..][0..n]) catch break;
                    self.pos += n;
                }
            }
            return self.make(.invalid, start);
        }
        const kind: TokenKind = switch (ch) {
            '(' => .l_paren,
            ')' => .r_paren,
            '{' => .l_brace,
            '}' => .r_brace,
            '[' => .l_bracket,
            ']' => .r_bracket,
            ',' => .comma,
            ';' => .semi,
            '?' => .question,
            '@' => .at,
            '^' => .caret,
            '%' => if (self.matchChar('=')) .percent_eq else .percent,
            ':' => if (self.matchChar(':')) .colon_colon else if (self.matchChar('=')) .store else .colon,
            '.' => if (self.matchChar('.')) (if (self.matchChar('=')) .dot_dot_eq else .dot_dot) else .dot,
            '+' => if (self.matchChar('%')) .plus_percent else if (self.matchChar('|')) .plus_pipe else if (self.matchChar('=')) .plus_eq else .plus,
            '-' => if (self.matchChar('>')) .arrow else if (self.matchChar('%')) .minus_percent else if (self.matchChar('|')) .minus_pipe else if (self.matchChar('=')) .minus_eq else .minus,
            '*' => if (self.matchChar('%')) .star_percent else if (self.matchChar('=')) .star_eq else .star,
            '/' => if (self.matchChar('=')) .slash_eq else .slash,
            '=' => if (self.matchChar('=')) .eq_eq else .eq,
            '!' => if (self.matchChar('=')) .bang_eq else .invalid,
            '<' => if (self.matchChar('<')) .shl else if (self.matchChar('=')) .lt_eq else .lt,
            '>' => if (self.matchChar('>')) .shr else if (self.matchChar('=')) .gt_eq else .gt,
            '&' => .amp,
            '|' => if (self.matchChar('|')) .invalid else .pipe,
            else => .invalid,
        };
        return self.make(kind, start);
    }

    fn matchChar(self: *Lexer, expected: u8) bool {
        if (self.pos >= self.source.len or self.source[self.pos] != expected) return false;
        self.pos += 1;
        return true;
    }

    fn make(self: *const Lexer, kind: TokenKind, start: usize) Token {
        return .{ .kind = kind, .span = .{ .file = self.file, .start = @intCast(start), .end = @intCast(self.pos) } };
    }
};

test "Lexer tokenizes mutual v0.1.0 tokens" {
    const gpa = std.testing.allocator;
    var lex = Lexer.init(.none, "pub fn add<t: Ord>(a: &t, b: &mut u64) -> u64 { a +% b }");
    const toks = try lex.tokenizeAll(gpa);
    defer gpa.free(toks);
    try std.testing.expectEqual(TokenKind.kw_pub, toks[0].kind);
    try std.testing.expectEqual(TokenKind.kw_fn, toks[1].kind);
    try std.testing.expectEqual(TokenKind.ident, toks[2].kind);
    try std.testing.expectEqual(TokenKind.lt, toks[3].kind);
}
