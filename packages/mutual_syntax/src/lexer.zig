const std = @import("std");
const base = @import("mutual_base");
const tok = @import("token.zig");

const FileId = base.FileId;
const Span = base.Span;
const Token = tok.Token;
const TokenKind = tok.TokenKind;

pub const Lexer = struct {
    file: FileId,
    source: []const u8,
    pos: usize = 0,

    pub fn init(file: FileId, source: []const u8) Lexer {
        return .{ .file = file, .source = source, .pos = 0 };
    }

    pub fn tokenizeAll(self: *Lexer, gpa: std.mem.Allocator) ![]Token {
        var list: std.ArrayList(Token) = .empty;
        errdefer list.deinit(gpa);
        var delimiters: std.ArrayList(TokenKind) = .empty;
        defer delimiters.deinit(gpa);
        while (true) {
            const t = self.next();
            if (list.getLastOrNull()) |prev| {
                const in_block = delimiters.getLastOrNull() == null or delimiters.getLast() == .l_brace;
                const prev_ends = endsStatement(prev.kind) or (prev.kind == .shr and startsKeywordStatement(t.kind));
                if (in_block and prev_ends and startsStatement(t.kind)) {
                    const gap = self.source[prev.span.end..t.span.start];
                    if (std.mem.indexOfScalar(u8, gap, '\n')) |offset| {
                        const start = prev.span.end + @as(u32, @intCast(offset));
                        try list.append(gpa, .{
                            .kind = .semi,
                            .span = .{ .file = self.file, .start = start, .end = start + 1 },
                            .implicit = true,
                        });
                    }
                }
            }
            switch (t.kind) {
                .l_paren, .l_bracket, .l_brace => try delimiters.append(gpa, t.kind),
                .r_paren, .r_bracket, .r_brace => _ = delimiters.pop(),
                else => {},
            }
            try list.append(gpa, t);
            if (t.kind == .eof) break;
        }
        return list.toOwnedSlice(gpa);
    }

    fn startsKeywordStatement(kind: TokenKind) bool {
        return switch (kind) {
            .kw_fn, .kw_pub, .kw_extern, .kw_type, .kw_copy, .kw_view, .kw_linear, .kw_pinned, .kw_trait, .kw_instance, .kw_alias, .kw_static, .kw_use, .kw_return, .kw_break, .kw_continue, .kw_become, .kw_if, .kw_match, .kw_while, .kw_loop, .kw_for, .kw_mut, .kw_unsafe, .at => true,
            else => false,
        };
    }

    fn endsStatement(kind: TokenKind) bool {
        return switch (kind) {
            .ident, .int_lit, .float_lit, .string_lit, .char_lit, .kw_true, .kw_false, .kw_return, .kw_continue, .kw_break, .question, .r_paren, .r_bracket, .r_brace, .gt => true,
            else => false,
        };
    }

    fn startsStatement(kind: TokenKind) bool {
        return switch (kind) {
            .ident, .int_lit, .float_lit, .string_lit, .char_lit, .at, .l_paren, .l_bracket, .amp, .star, .minus, .kw_copy, .kw_instance, .kw_true, .kw_false, .kw_fn, .kw_mut, .kw_pub, .kw_return, .kw_break, .kw_continue, .kw_become, .kw_type, .kw_trait, .kw_alias, .kw_static, .kw_linear, .kw_pinned, .kw_view, .kw_extern, .kw_if, .kw_for, .kw_loop, .kw_while, .kw_match, .kw_move, .kw_unsafe, .kw_not, .kw_use => true,
            else => false,
        };
    }

    pub fn next(self: *Lexer) Token {
        self.skipTrivia();
        const start = self.pos;
        if (start >= self.source.len) {
            return .{ .kind = .eof, .span = .{ .file = self.file, .start = @intCast(start), .end = @intCast(start) } };
        }
        const ch = self.source[self.pos];
        self.pos += 1;

        if (isIdentStart(ch)) {
            while (self.pos < self.source.len and isIdentCont(self.source[self.pos])) : (self.pos += 1) {}
            const slice = self.source[start..self.pos];
            const kind = tok.keywordLookup(slice) orelse .ident;
            return self.make(kind, start);
        }

        if (std.ascii.isDigit(ch)) {
            if (ch == '0' and self.pos < self.source.len and (self.source[self.pos] == 'x' or self.source[self.pos] == 'X')) {
                self.pos += 1;
                while (self.pos < self.source.len and (std.ascii.isHex(self.source[self.pos]) or self.source[self.pos] == '_')) : (self.pos += 1) {}
            } else if (ch == '0' and self.pos < self.source.len and (self.source[self.pos] == 'b' or self.source[self.pos] == 'B')) {
                self.pos += 1;
                while (self.pos < self.source.len and (self.source[self.pos] == '0' or self.source[self.pos] == '1' or self.source[self.pos] == '_')) : (self.pos += 1) {}
            } else {
                while (self.pos < self.source.len and (std.ascii.isDigit(self.source[self.pos]) or self.source[self.pos] == '_')) : (self.pos += 1) {}
                if (self.pos + 1 < self.source.len and self.source[self.pos] == '.' and std.ascii.isDigit(self.source[self.pos + 1])) {
                    self.pos += 1;
                    while (self.pos < self.source.len and std.ascii.isDigit(self.source[self.pos])) self.pos += 1;
                    return self.make(.float_lit, start);
                }
            }
            return self.make(.int_lit, start);
        }

        if (ch == '"') {
            while (self.pos < self.source.len) {
                const c = self.source[self.pos];
                self.pos += 1;
                if (c == '\\' and self.pos < self.source.len) {
                    self.pos += 1;
                } else if (c == '"') {
                    return self.make(.string_lit, start);
                }
            }
            return self.make(.invalid, start);
        }

        if (ch == '\'') {
            if (self.pos < self.source.len and self.source[self.pos] == '\\') {
                self.pos += 1;
            }
            if (self.pos < self.source.len) self.pos += 1;
            if (self.pos < self.source.len and self.source[self.pos] == '\'') {
                self.pos += 1;
                return self.make(.char_lit, start);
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
            '&' => if (self.matchChar('&')) .invalid else .amp,
            '|' => if (self.matchChar('|')) .invalid else .pipe,
            else => .invalid,
        };
        return self.make(kind, start);
    }

    fn matchChar(self: *Lexer, expected: u8) bool {
        if (self.pos < self.source.len and self.source[self.pos] == expected) {
            self.pos += 1;
            return true;
        }
        return false;
    }

    fn skipTrivia(self: *Lexer) void {
        while (self.pos < self.source.len) {
            const c = self.source[self.pos];
            if (c == ' ' or c == '\t' or c == '\r' or c == '\n') {
                self.pos += 1;
                continue;
            }
            if (c == '-' and self.pos + 1 < self.source.len and self.source[self.pos + 1] == '-') {
                self.pos += 2;
                while (self.pos < self.source.len and self.source[self.pos] != '\n') : (self.pos += 1) {}
                continue;
            }
            break;
        }
    }

    fn make(self: *const Lexer, kind: TokenKind, start: usize) Token {
        return .{
            .kind = kind,
            .span = .{ .file = self.file, .start = @intCast(start), .end = @intCast(self.pos) },
        };
    }

    fn isIdentStart(c: u8) bool {
        return std.ascii.isAlphabetic(c) or c == '_';
    }

    fn isIdentCont(c: u8) bool {
        return std.ascii.isAlphanumeric(c) or c == '_';
    }
};

test "Lexer tokenizes mutual v0.1.0 tokens" {
    const gpa = std.testing.allocator;
    const src = "pub fn add<t: Ord>(a: &t, b: &mut u64) -> u64 { a +% b }";
    var lex = Lexer.init(.none, src);
    const toks = try lex.tokenizeAll(gpa);
    defer gpa.free(toks);

    try std.testing.expectEqual(TokenKind.kw_pub, toks[0].kind);
    try std.testing.expectEqual(TokenKind.kw_fn, toks[1].kind);
    try std.testing.expectEqual(TokenKind.ident, toks[2].kind);
    try std.testing.expectEqual(TokenKind.lt, toks[3].kind);
}
