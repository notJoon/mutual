const std = @import("std");
const base = @import("mutual_base");
const tok = @import("token.zig");
const lex_mod = @import("lexer.zig");
const ast_mod = @import("ast.zig");

const Span = base.Span;
const SymbolId = base.SymbolId;
const Token = tok.Token;
const TokenKind = tok.TokenKind;
const Ast = ast_mod.Ast;

pub const ParseError = error{OutOfMemory};

pub fn parseSource(gpa: std.mem.Allocator, file: base.FileId, source: []const u8, interner: *base.Interner, diags: *base.DiagnosticBag) ParseError!Ast {
    var lexer = lex_mod.Lexer.init(file, source);
    const tokens = try lexer.tokenizeAll(gpa);
    defer gpa.free(tokens);
    var p = Parser{ .gpa = gpa, .source = source, .tokens = tokens, .interner = interner, .diags = diags, .ast = Ast.init(gpa) };
    errdefer p.ast.deinit(gpa);
    while (!p.isAt(.eof)) {
        if (p.eat(.semi)) continue;
        const before = p.pos;
        if (try p.parseItem()) |id| {
            try p.ast.top_level_items.append(gpa, id);
            if (!p.isAt(.eof)) _ = try p.expect(.semi);
        } else if (p.pos == before) {
            try p.err(p.peek().span, "unexpected token at top level", .{});
            p.advance();
        }
    }
    return p.ast;
}

const Parser = struct {
    gpa: std.mem.Allocator,
    source: []const u8,
    tokens: []const Token,
    pos: usize = 0,
    subject: ?ast_mod.TypeExprId = null,
    impl_scope: []const ast_mod.GenericParam = &.{},
    pending_gt: bool = false,
    pending_gt_span: Span = Span.dummy,
    interner: *base.Interner,
    diags: *base.DiagnosticBag,
    ast: Ast,

    fn err(self: *Parser, span: Span, comptime fmt: []const u8, args: anytype) ParseError!void {
        try self.diags.addError(self.gpa, .syntax_error, span, fmt, args);
    }
    fn mkExpr(self: *Parser, start: Span, kind: @FieldType(ast_mod.Expr, "kind")) ParseError!ast_mod.ExprId {
        return self.ast.addExpr(self.gpa, .{ .span = Span.merge(start, self.peek().span), .kind = kind });
    }
    fn mkTy(self: *Parser, start: Span, kind: @FieldType(ast_mod.TypeExpr, "kind")) ParseError!ast_mod.TypeExprId {
        return self.ast.addType(self.gpa, .{ .span = Span.merge(start, self.peek().span), .kind = kind });
    }
    fn mkPat(self: *Parser, start: Span, kind: @FieldType(ast_mod.Pattern, "kind")) ParseError!ast_mod.PatternId {
        return self.ast.addPattern(self.gpa, .{ .span = Span.merge(start, self.peek().span), .kind = kind });
    }
    fn peek(self: *const Parser) Token {
        return self.peekAt(0);
    }
    fn peekAt(self: *const Parser, off: usize) Token {
        if (self.pending_gt) return if (off == 0) .{ .kind = .gt, .span = self.pending_gt_span } else self.tokens[@min(self.pos + off - 1, self.tokens.len - 1)];
        return self.tokens[@min(self.pos + off, self.tokens.len - 1)];
    }
    fn isAt(self: *const Parser, k: TokenKind) bool {
        return self.peek().kind == k;
    }
    fn advance(self: *Parser) void {
        if (self.pending_gt) self.pending_gt = false else if (self.pos + 1 < self.tokens.len) self.pos += 1;
    }
    fn eat(self: *Parser, k: TokenKind) bool {
        if (!self.isAt(k)) return false;
        self.advance();
        return true;
    }
    fn isAtGt(self: *const Parser) bool {
        return self.pending_gt or self.isAt(.gt) or self.isAt(.shr);
    }
    fn eatGt(self: *Parser) bool {
        if (self.pending_gt) {
            self.pending_gt = false;
            return true;
        }
        if (self.eat(.gt)) return true;
        if (!self.isAt(.shr)) return false;
        const sp = self.peek().span;
        self.advance();
        self.pending_gt = true;
        self.pending_gt_span = .{ .file = sp.file, .start = sp.start + 1, .end = sp.end };
        return true;
    }
    fn expectGt(self: *Parser) ParseError!bool {
        if (self.eatGt()) return true;
        try self.err(self.peek().span, "expected `>`, found `{s}`", .{@tagName(self.peek().kind)});
        return false;
    }
    fn expect(self: *Parser, k: TokenKind) ParseError!bool {
        if (self.eat(k)) return true;
        try self.err(self.peek().span, "expected `{s}`, found `{s}`", .{ @tagName(k), @tagName(self.peek().kind) });
        return false;
    }
    fn text(self: *const Parser, t: Token) []const u8 {
        return self.source[t.span.start..t.span.end];
    }
    fn wordAt(self: *const Parser, off: usize, w: []const u8) bool {
        const t = self.peekAt(off);
        return t.kind == .ident and std.mem.eql(u8, self.text(t), w);
    }

    fn prependFirst(self: *Parser, comptime T: type, first: T, rest: []const T) ParseError![]const T {
        const all = try self.ast.arena.allocator().alloc(T, rest.len + 1);
        all[0] = first;
        @memcpy(all[1..], rest);
        return all;
    }

    fn deferred(self: *Parser, span: Span, feature: []const u8) !void {
        try self.diags.addError(self.gpa, .unsupported_feature, span, "deferred to v0.2: {s}", .{feature});
    }

    fn parseIdent(self: *Parser) ParseError!?SymbolId {
        if (!self.isAt(.ident)) {
            try self.err(self.peek().span, "expected identifier", .{});
            return null;
        }
        const t = self.peek();
        self.advance();
        const name = self.text(t);
        if (std.mem.eql(u8, name, "Self") or std.mem.eql(u8, name, "self")) try self.err(t.span, "reserved identifier", .{});
        return try self.interner.intern(self.gpa, name);
    }

    fn takeSymbol(self: *Parser) !SymbolId {
        const t = self.peek();
        self.advance();
        return self.interner.intern(self.gpa, self.text(t));
    }

    fn pathHead(self: *Parser) ParseError!?SymbolId {
        if (!self.wordAt(0, "Self")) return self.parseIdent();
        if (self.subject) |id| {
            const ty = self.ast.types.items[id.index()].kind;
            if (ty == .named and ty.named.path.len == 1 and !std.mem.eql(u8, self.interner.resolve(ty.named.path[0]), "Self")) {
                self.advance();
                return ty.named.path[0];
            }
        }
        return self.parseIdent();
    }

    fn parseName(self: *Parser, upper: bool) ParseError!?SymbolId {
        const t = self.peek();
        const name = try self.parseIdent() orelse return null;
        if (std.ascii.isUpper(self.text(t)[0]) != upper) try self.err(t.span, "expected {s} name", .{if (upper) "uppercase" else "lowercase"});
        return name;
    }

    fn parseList(self: *Parser, comptime T: type, close: ?TokenKind, sep: TokenKind, comptime item_fn: fn (*Parser) ParseError!?T) ParseError![]const T {
        var list: std.ArrayList(T) = .empty;
        defer list.deinit(self.gpa);
        while (!self.isAt(.eof)) {
            if (close) |c| if (if (c == .gt) self.isAtGt() else self.isAt(c)) break;
            if (try item_fn(self)) |v| try list.append(self.gpa, v) else break;
            if (!self.eat(sep)) {
                if (close == .r_brace and self.peek().implicit) self.advance() else break;
            }
        }
        if (close) |c| _ = if (c == .gt) try self.expectGt() else try self.expect(c);
        return self.ast.dupe(T, list.items);
    }

    fn parseAttributes(self: *Parser) ParseError![]const ast_mod.Attribute {
        var list: std.ArrayList(ast_mod.Attribute) = .empty;
        defer list.deinit(self.gpa);
        while (self.eat(.at)) {
            const start = self.peek().span;
            const name = (try self.parseIdent()) orelse break;
            const args = if (self.eat(.l_paren)) try self.parseList(ast_mod.ExprId, .r_paren, .comma, parseExprOpt) else &[_]ast_mod.ExprId{};
            const arg: ?SymbolId = if (args.len > 0 and self.ast.exprs.items[args[0].index()].kind == .path and self.ast.exprs.items[args[0].index()].kind.path.len == 1) self.ast.exprs.items[args[0].index()].kind.path[0] else null;
            const end = self.peek().span;
            _ = self.eat(.semi);
            try list.append(self.gpa, .{ .name = name, .arg = arg, .span = Span.merge(start, end) });
        }
        return self.ast.dupe(ast_mod.Attribute, list.items);
    }

    fn parseExprOpt(self: *Parser) ParseError!?ast_mod.ExprId {
        return try self.parseExpr();
    }
    fn parseTypeOpt(self: *Parser) ParseError!?ast_mod.TypeExprId {
        return try self.parseTypeExpr();
    }
    fn parsePatOpt(self: *Parser) ParseError!?ast_mod.PatternId {
        if (self.isAt(.ident) and self.peekAt(1).kind == .colon) {
            try self.err(self.peek().span, "cannot mix positional and named patterns", .{});
            self.advance();
            self.advance();
        }
        return try self.parsePattern();
    }
    fn parseBoundOpt(self: *Parser) ParseError!?ast_mod.TypeBound {
        return try self.parseTypeBound();
    }
    /// Decodes `\n`, `\t`, `\r`, `\0`, `\\`, `\"`, `\'` into `out`; returns the length.
    fn unescape(src: []const u8, out: []u8) usize {
        var n: usize = 0;
        var i: usize = 0;
        while (i < src.len and n < out.len) : (i += 1) {
            var c = src[i];
            if (c == '\\' and i + 1 < src.len) {
                i += 1;
                c = switch (src[i]) {
                    'n' => '\n',
                    't' => '\t',
                    'r' => '\r',
                    '0' => 0,
                    else => src[i],
                };
            }
            out[n] = c;
            n += 1;
        }
        return n;
    }
    fn parseArgOpt(self: *Parser) ParseError!?ast_mod.ExprId {
        return try self.parseArg();
    }
    fn parseTypeArgOpt(self: *Parser) ParseError!?ast_mod.TypeExprId {
        const t = self.peek();
        return if (self.eat(.int_lit)) try self.ast.addType(self.gpa, .{ .span = t.span, .kind = .{ .int_arg = try self.integer(t) } }) else try self.parseTypeExpr();
    }
    fn parseGenericParamOpt(self: *Parser) ParseError!?ast_mod.GenericParam {
        const sp = self.peek().span;
        const name = (try self.parseName(false)) orelse return null;
        return .{ .name = name, .bounds = if (self.eat(.colon)) try self.parseList(ast_mod.TypeBound, null, .plus, parseBoundOpt) else &.{}, .span = Span.merge(sp, self.peek().span) };
    }
    fn parseFnParamOpt(self: *Parser) ParseError!?ast_mod.FnParam {
        const sp = self.peek().span;
        const m = self.eat(.kw_mut);
        const name = (try self.parseName(false)) orelse return null;
        _ = try self.expect(.colon);
        return .{ .name = name, .is_mut = m, .ty = try self.parseTypeExpr(), .span = Span.merge(sp, self.peek().span) };
    }
    fn parseOriginOpt(self: *Parser) ParseError!?ast_mod.OriginExpr {
        const sp = self.peek().span;
        const disj = self.wordAt(0, "disjoint");
        if (disj) self.advance();
        const deref = self.eat(.star);
        const name = if (self.wordAt(0, "self")) try self.takeSymbol() else (try self.parseIdent()) orelse return null;
        const fields = if (self.eat(.dot)) try self.parseList(SymbolId, null, .dot, parseIdent) else &[_]SymbolId{};
        return .{ .fields = fields, .is_deref = deref, .is_disjoint = disj, .name = name, .span = Span.merge(sp, self.peek().span) };
    }
    fn parseStructFieldOpt(self: *Parser) ParseError!?ast_mod.StructField {
        const sp = self.peek().span;
        const fp = self.eat(.kw_pub);
        const fname = try self.parseName(false) orelse return null;
        _ = try self.expect(.colon);
        return .{ .is_pub = fp, .name = fname, .ty = try self.parseTypeExpr(), .span = sp };
    }
    fn parseEnumVariantOpt(self: *Parser) ParseError!?ast_mod.EnumVariant {
        const vsp = self.peek().span;
        const vname = (try self.parseName(true)) orelse return null;
        var payload: std.ArrayList(ast_mod.TypeExprId) = .empty;
        defer payload.deinit(self.gpa);
        var named: std.ArrayList(ast_mod.StructField) = .empty;
        defer named.deinit(self.gpa);
        if (self.eat(.l_paren)) {
            if (self.isAt(.r_paren)) try self.err(vsp, "omit parentheses for a variant without fields", .{});
            while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
                const sp = self.peek().span;
                if (self.eat(.kw_pub)) try self.err(sp, "variant fields cannot be `pub`", .{});
                const has_name = self.isAt(.ident) and self.peekAt(1).kind == .colon;
                if (has_name) {
                    const f = (try self.parseName(false)).?;
                    self.advance();
                    try named.append(self.gpa, .{ .is_pub = true, .name = f, .ty = try self.parseTypeExpr(), .span = sp });
                } else try payload.append(self.gpa, try self.parseTypeExpr());
                if (!self.eat(.comma) or self.isAt(.r_paren)) break;
            }
            _ = try self.expect(.r_paren);
            if (named.items.len != 0 and payload.items.len != 0)
                try self.err(vsp, "cannot mix named and positional variant fields", .{});
        }
        return .{ .name = vname, .payload_types = try self.ast.dupe(ast_mod.TypeExprId, payload.items), .named_fields = try self.ast.dupe(ast_mod.StructField, named.items), .span = Span.merge(vsp, self.peek().span) };
    }

    fn parseItem(self: *Parser) ParseError!?ast_mod.ItemId {
        const start = self.peek().span;
        const attrs = try self.parseAttributes();
        const is_pub = self.eat(.kw_pub);
        if (self.eat(.kw_use) or (self.isAt(.ident) and std.mem.eql(u8, self.text(self.peek()), "module") and self.peekAt(1).kind == .ident)) {
            try self.deferred(start, "module declarations and imports");
            while (!self.isAt(.eof) and !self.isAt(.semi)) self.advance();
            return null;
        }
        const is_static = self.eat(.kw_static);
        if (is_static or (self.isAt(.ident) and self.peekAt(1).kind == .colon)) {
            if (is_static and self.eat(.kw_mut)) try self.err(start, "`static mut` is not supported in v0.1.0", .{});
            const name = (if (is_static) try self.parseName(true) else try self.parseIdent()) orelse .empty;
            _ = try self.expect(.colon);
            const ty = try self.parseTypeExpr();
            _ = try self.expect(.eq);
            const val = try self.parseExpr();
            const sp = Span.merge(start, self.peek().span);
            return try self.ast.addItem(self.gpa, .{ .span = sp, .kind = .{ .static_decl = .{ .span = sp, .is_pub = is_pub, .name = name, .ty = ty, .init = val } } });
        }
        if (self.isAt(.kw_fn) or (self.isAt(.kw_extern) and self.peekAt(1).kind == .kw_fn)) {
            const d = try self.parseFnDecl(is_pub, attrs, start, .function);
            return try self.ast.addItem(self.gpa, .{ .span = d.span, .kind = .{ .fn_decl = d } });
        }
        if (self.isAt(.kw_copy) or self.isAt(.kw_struct) or self.isAt(.kw_enum) or self.wordAt(0, "type") or self.isAt(.kw_view) or self.isAt(.kw_linear) or self.isAt(.kw_pinned) or self.isAt(.kw_extern))
            return try self.parseTypeDecl(is_pub, attrs, start);
        if (self.eat(.kw_trait)) {
            const name = (try self.parseName(true)) orelse .empty;
            const symbol = try self.interner.intern(self.gpa, "Self");
            self.subject = try self.mkTy(start, .{ .named = .{ .path = try self.ast.dupe(SymbolId, &.{symbol}), .args = &.{} } });
            defer self.subject = null;
            const all = try self.prependFirst(ast_mod.GenericParam, .{ .name = symbol, .span = start }, try self.parseGenericParams());
            const generics = try self.parseWhere(all);
            const body = try self.parseTraitOrImplBody(true, false);
            const sp = Span.merge(start, self.peek().span);
            return try self.ast.addItem(self.gpa, .{ .span = sp, .kind = .{ .trait_decl = .{ .is_pub = is_pub, .name = name, .generic_params = generics, .methods = body, .span = sp } } });
        }
        const inherent = self.eat(.kw_impl);
        if (inherent or self.eat(.kw_instance)) {
            if (inherent and is_pub) try self.err(start, "put pub on individual impl items", .{});
            const generics = try self.parseGenericParams();
            const first = if (inherent) null else try self.parseTypeExpr();
            if (!inherent) _ = try self.expect(.kw_for);
            const target = try self.parseTypeExpr();
            const target_end = self.tokens[self.pos - 1].span.end;
            if (first) |tr| {
                const ref = &self.ast.types.items[tr.index()].kind;
                if (ref.* == .named) {
                    ref.named.args = try self.prependFirst(ast_mod.TypeExprId, target, ref.named.args);
                } else try self.err(start, "expected trait name", .{});
            }
            self.subject = target;
            defer self.subject = null;
            const scope = if (inherent) try self.prependFirst(ast_mod.GenericParam, .{ .name = try self.interner.intern(self.gpa, "Self"), .span = start }, generics) else generics;
            const all = try self.parseWhere(scope);
            if (inherent) self.impl_scope = all;
            defer self.impl_scope = &.{};
            const constrained = if (inherent) all[1..] else all;
            const body = try self.parseTraitOrImplBody(false, inherent);
            const sp = Span.merge(start, self.peek().span);
            return try self.ast.addItem(self.gpa, .{ .span = sp, .kind = .{ .impl_decl = .{ .generic_params = constrained, .trait_ref = first, .target_type = target, .target_end = target_end, .methods = body, .span = sp } } });
        }
        if (self.eat(.kw_alias)) {
            const name = (try self.parseName(true)) orelse .empty;
            const generics = try self.parseGenericParams();
            _ = try self.expect(.eq);
            const target = try self.parseTypeExpr();
            const sp = Span.merge(start, self.peek().span);
            return try self.ast.addItem(self.gpa, .{ .span = sp, .kind = .{ .type_alias = .{ .is_pub = is_pub, .name = name, .generic_params = generics, .target = target, .span = sp } } });
        }
        return null;
    }

    fn parseTraitOrImplBody(self: *Parser, is_trait: bool, inherent: bool) ParseError![]const ast_mod.FnDecl {
        self.beforeBlock();
        _ = try self.expect(.l_brace);
        var ms: std.ArrayList(ast_mod.FnDecl) = .empty;
        defer ms.deinit(self.gpa);
        while (!self.isAt(.r_brace) and !self.isAt(.eof)) {
            if (self.eat(.semi)) continue;
            if (self.wordAt(0, "type")) {
                self.advance();
                try self.deferred(self.peek().span, "associated types");
                while (!self.isAt(.r_brace) and !self.isAt(.eof) and !self.isAt(.semi)) self.advance();
            } else {
                const msp = self.peek().span;
                const mattrs = try self.parseAttributes();
                const before = self.pos;
                const public = inherent and self.eat(.kw_pub);
                if (self.isAt(.kw_extern)) try self.err(msp, "expected method", .{});
                try ms.append(self.gpa, try self.parseFnDecl(public, mattrs, msp, if (is_trait) .trait else .method));
                if (self.pos == before) self.advance();
                if (!self.isAt(.r_brace) and !self.diags.hasErrors()) _ = try self.expect(.semi);
            }
        }
        _ = try self.expect(.r_brace);
        return self.ast.dupe(ast_mod.FnDecl, ms.items);
    }

    fn parseGenericParams(self: *Parser) ParseError![]const ast_mod.GenericParam {
        return if (self.eat(.lt)) self.parseList(ast_mod.GenericParam, .gt, .comma, parseGenericParamOpt) else &.{};
    }
    fn parseTypeArgs(self: *Parser) ParseError![]const ast_mod.TypeExprId {
        _ = try self.expect(.lt);
        return self.parseList(ast_mod.TypeExprId, .gt, .comma, parseTypeArgOpt);
    }
    fn parseTypePath(self: *Parser) ParseError![]const SymbolId {
        const start = self.peek().span;
        const path = try self.parseList(SymbolId, null, .dot, parseIdent);
        if (path.len > 1) try self.deferred(start, "associated types and qualified module names");
        return path;
    }
    fn parseOriginClause(self: *Parser) ParseError!?[]const ast_mod.OriginExpr {
        return if (self.eat(.kw_from)) try self.parseList(ast_mod.OriginExpr, null, .comma, parseOriginOpt) else null;
    }

    fn parseTypeBound(self: *Parser) ParseError!ast_mod.TypeBound {
        const start = self.peek().span;
        if (self.isAt(.kw_mut) or self.isAt(.kw_once) or self.isAt(.amp) or self.isAt(.star) or self.isAt(.l_bracket)) {
            const sig = try self.parseTypeExpr();
            if (self.ast.types.items[sig.index()].kind == .impl_trait) return self.ast.types.items[sig.index()].kind.impl_trait.bounds[0];
            try self.err(start, "expected a callable bound", .{});
            return .{ .span = start, .path = &.{} };
        }
        if (self.eat(.l_paren)) {
            if (self.eat(.r_paren)) {
                if (self.eat(.arrow)) return self.callableBound(try self.mkTy(start, .unit), try self.parseTypeExpr(), .ident, start);
                try self.err(start, "expected a callable bound", .{});
                return .{ .span = start, .path = &.{} };
            }
            const first = try self.parseTypeExpr();
            if (self.eat(.comma)) {
                const all = try self.prependFirst(ast_mod.TypeExprId, first, try self.parseList(ast_mod.TypeExprId, .r_paren, .comma, parseTypeOpt));
                _ = try self.expect(.arrow);
                return self.callableBound(try self.mkTy(start, .{ .tuple = all }), try self.parseTypeExpr(), .ident, start);
            }
            _ = try self.expect(.r_paren);
            if (self.eat(.arrow)) return self.callableBound(first, try self.parseTypeExpr(), .ident, start);
            if (self.ast.types.items[first.index()].kind == .impl_trait) return self.ast.types.items[first.index()].kind.impl_trait.bounds[0];
            try self.err(start, "expected a callable bound", .{});
            return .{ .span = start, .path = &.{} };
        }
        const relaxed = self.eat(.question);
        const path = try self.parseTypePath();
        const args = if (self.isAt(.lt)) try self.parseTypeArgs() else &[_]ast_mod.TypeExprId{};
        if (!relaxed and self.eat(.arrow)) return self.callableBound(try self.mkTy(start, .{ .named = .{ .path = path, .args = args } }), try self.parseTypeExpr(), .ident, start);
        return .{ .relaxed = relaxed, .path = path, .args = args, .span = Span.merge(start, self.peek().span) };
    }

    fn parseWhere(self: *Parser, params: []const ast_mod.GenericParam) ParseError![]const ast_mod.GenericParam {
        if (!self.eat(.kw_where)) return params;
        const out = try self.ast.arena.allocator().dupe(ast_mod.GenericParam, params);
        while (true) {
            const sp = self.peek().span;
            const name = if (self.wordAt(0, "Self")) try self.takeSymbol() else (try self.parseIdent()) orelse break;
            if (self.eat(.dot)) {
                try self.deferred(sp, "associated type bounds");
                _ = try self.parseIdent();
            }
            _ = try self.expect(.colon);
            const extra = try self.parseList(ast_mod.TypeBound, null, .plus, parseBoundOpt);
            for (out) |*p| if (p.name == name) {
                p.bounds = try std.mem.concat(self.ast.arena.allocator(), ast_mod.TypeBound, &.{ p.bounds, extra });
                break;
            } else {} else try self.diags.addError(self.gpa, .unresolved_name, sp, "unknown type parameter in where clause", .{});
            if (!self.eat(.comma)) break;
        }
        return out;
    }

    fn parseFnDecl(self: *Parser, is_pub: bool, attrs: []const ast_mod.Attribute, start: Span, context: enum { function, trait, method }) ParseError!ast_mod.FnDecl {
        const outer = if (context == .method) self.impl_scope else &[_]ast_mod.GenericParam{};
        const block_subject = self.subject;
        defer self.subject = block_subject;
        // Each item can strengthen the block parameters, so its Self needs its own resolution.
        if (outer.len != 0) {
            var ty = self.ast.types.items[block_subject.?.index()];
            if (ty.kind == .named) {
                const args = try self.ast.arena.allocator().dupe(ast_mod.TypeExprId, ty.kind.named.args);
                for (args) |*arg| arg.* = try self.ast.addType(self.gpa, self.ast.types.items[arg.index()]);
                ty.kind.named.args = args;
                self.subject = try self.ast.addType(self.gpa, ty);
            }
        }
        const is_extern = self.eat(.kw_extern);
        _ = try self.expect(.kw_fn);
        const name = (try self.parseName(false)) orelse .empty;
        const generics = try self.parseGenericParams();
        _ = try self.expect(.l_paren);
        const recv = context != .function and (self.wordAt(0, "self") or
            ((self.isAt(.amp) or self.isAt(.kw_mut)) and self.wordAt(1, "self")) or
            (self.isAt(.amp) and self.peekAt(1).kind == .kw_mut and self.wordAt(2, "self")));
        var receiver: ast_mod.Receiver = .none;
        const params = if (recv) blk: {
            const sp = self.peek().span;
            const borrow = self.eat(.amp);
            const mutable = self.eat(.kw_mut);
            const symbol = try self.takeSymbol();
            if (self.eat(.colon)) {
                try self.err(sp, "a self receiver cannot have an explicit type", .{});
                _ = try self.parseTypeExpr();
            }
            receiver = if (borrow) (if (mutable) .exclusive else .shared) else (if (mutable) .mutable else .value);
            const subject = self.subject.?;
            const ty = if (borrow) try self.mkTy(sp, .{ .ref_ty = .{ .kind = if (mutable) .exclusive else .shared, .inner = subject } }) else subject;
            const first = ast_mod.FnParam{ .name = symbol, .is_mut = mutable and !borrow, .ty = ty, .span = sp };
            if (!self.isAt(.r_paren)) _ = try self.expect(.comma);
            break :blk try self.prependFirst(ast_mod.FnParam, first, try self.parseList(ast_mod.FnParam, .r_paren, .comma, parseFnParamOpt));
        } else try self.parseList(ast_mod.FnParam, .r_paren, .comma, parseFnParamOpt);
        const ret_type = if (self.eat(.arrow)) try self.parseTypeExpr() else null;
        const from_offset = self.peek().span.start;
        const from_clause = try self.parseOriginClause();
        const scope = if (outer.len == 0) generics else try std.mem.concat(self.ast.arena.allocator(), ast_mod.GenericParam, &.{ outer, generics });
        const all = try self.parseWhere(scope);
        const constrained = if (outer.len == 0) all else all[1..];
        self.beforeBlock();
        var body: ?ast_mod.ExprId = null;
        if (!is_extern and self.isAt(.l_brace)) body = try self.parseBlockExpr() else if (!is_extern and self.eat(.eq)) body = try self.parseExpr() else if (!is_extern and context != .trait) try self.err(self.peek().span, "expected function body", .{});
        return .{ .impl_subject = if (outer.len == 0) null else self.subject, .self_bounds = if (outer.len == 0) &.{} else all[0].bounds, .receiver = receiver, .is_pub = is_pub, .is_extern = is_extern, .attrs = attrs, .name = name, .generic_params = constrained, .params = params, .ret_type = ret_type, .from_offset = from_offset, .from_clause = from_clause, .body = body, .span = Span.merge(start, self.peek().span) };
    }

    fn parseTypeDecl(self: *Parser, is_pub: bool, attrs: []const ast_mod.Attribute, start: Span) ParseError!?ast_mod.ItemId {
        var is_copy = false;
        var is_view = false;
        var is_linear = false;
        var is_extern = false;
        while (true) {
            const flag = switch (self.peek().kind) {
                .kw_copy => &is_copy,
                .kw_view => &is_view,
                .kw_linear => &is_linear,
                .kw_pinned => {
                    try self.deferred(self.peek().span, "pinned types");
                    self.advance();
                    continue;
                },
                .kw_extern => &is_extern,
                else => break,
            };
            if (flag.*) try self.err(self.peek().span, "duplicate type modifier", .{});
            flag.* = true;
            self.advance();
        }
        if (is_copy and is_linear)
            try self.err(start, "incompatible type modifiers", .{});
        const is_enum = self.eat(.kw_enum);
        if (!is_enum and !self.eat(.kw_struct)) {
            try self.err(self.peek().span, "expected `struct` or `enum` for a type declaration", .{});
            while (!self.isAt(.semi) and !self.isAt(.eof)) self.advance();
            return null;
        }
        if (is_enum and is_extern) try self.err(start, "`extern` is only allowed on structs", .{});
        const name = (try self.parseName(true)) orelse .empty;
        const generics = try self.parseGenericParams();
        self.beforeBlock();
        _ = try self.expect(.l_brace);
        if (is_enum) {
            const variants = try self.parseList(ast_mod.EnumVariant, .r_brace, .comma, parseEnumVariantOpt);
            if (variants.len == 0) try self.err(start, "an enum needs at least one variant", .{});
            const sp = Span.merge(start, self.peek().span);
            return try self.ast.addItem(self.gpa, .{ .span = sp, .kind = .{ .enum_decl = .{ .is_pub = is_pub, .attrs = attrs, .is_copy = is_copy, .is_view = is_view, .is_linear = is_linear, .name = name, .generic_params = generics, .variants = variants, .span = sp } } });
        }
        const fields = try self.parseList(ast_mod.StructField, .r_brace, .comma, parseStructFieldOpt);
        const sp = Span.merge(start, self.peek().span);
        return try self.ast.addItem(self.gpa, .{ .span = sp, .kind = .{ .struct_decl = .{ .is_pub = is_pub, .attrs = attrs, .is_copy = is_copy, .is_view = is_view, .is_linear = is_linear, .is_extern = is_extern, .name = name, .generic_params = generics, .fields = fields, .span = sp } } });
    }

    fn parseTypeExpr(self: *Parser) ParseError!ast_mod.TypeExprId {
        const start = self.peek().span;
        const access = self.peek().kind;
        const qual = self.eat(.kw_mut) or self.eat(.kw_once);
        const input = try self.parseViewType();
        if (!qual and !self.isAt(.arrow)) return input;
        _ = try self.expect(.arrow);
        return self.mkTy(start, .{ .impl_trait = .{ .bounds = try self.ast.dupe(ast_mod.TypeBound, &.{try self.callableBound(input, try self.parseTypeExpr(), access, start)}) } });
    }

    fn callableBound(self: *Parser, input: ast_mod.TypeExprId, ret: ast_mod.TypeExprId, access: TokenKind, span: Span) ParseError!ast_mod.TypeBound {
        const name = try self.interner.intern(self.gpa, switch (access) {
            .kw_mut => "FnMut",
            .kw_once => "FnOnce",
            else => "Fn",
        });
        return .{ .span = span, .path = try self.ast.dupe(SymbolId, &.{name}), .fn_ret = ret, .fn_params = switch (self.ast.types.items[input.index()].kind) {
            .unit => &.{},
            .tuple => |es| es,
            else => try self.ast.dupe(ast_mod.TypeExprId, &.{input}),
        } };
    }

    fn parseViewType(self: *Parser) ParseError!ast_mod.TypeExprId {
        const start = self.peek().span;
        if (self.eat(.amp)) return self.mkTy(start, .{ .ref_ty = .{ .kind = if (self.eat(.kw_mut)) .exclusive else if (self.eat(.kw_out)) .out else .shared, .inner = try self.parseViewType() } });
        if (self.eat(.star)) return self.mkTy(start, .{ .raw_ptr = .{ .is_mut = self.eat(.kw_mut), .inner = try self.parseViewType() } });
        if (self.eat(.l_bracket)) {
            const elem = try self.parseTypeExpr();
            if (self.eat(.semi)) {
                const len = try self.parseExpr();
                _ = try self.expect(.r_bracket);
                return self.mkTy(start, .{ .array = .{ .elem = elem, .len = len } });
            }
            _ = try self.expect(.r_bracket);
            return self.mkTy(start, .{ .slice = elem });
        }
        if (self.eat(.l_paren)) return if (self.eat(.r_paren)) self.mkTy(start, .unit) else self.mkTy(start, .{ .tuple = try self.parseList(ast_mod.TypeExprId, .r_paren, .comma, parseTypeOpt) });
        if (self.isAt(.kw_dyn) or self.isAt(.kw_fn)) {
            const dyn = self.eat(.kw_dyn);
            if (!dyn) self.advance();
            var bounds: []const ast_mod.TypeBound = &.{};
            if (!self.eat(.l_paren)) {
                bounds = try self.ast.dupe(ast_mod.TypeBound, &.{try self.parseTypeBound()});
            } else if (self.scanFor(.plus, true) != null) {
                bounds = try self.parseList(ast_mod.TypeBound, .r_paren, .plus, parseBoundOpt);
            } else {
                if (!dyn and (self.isAt(.kw_mut) or self.isAt(.kw_once))) try self.err(self.peek().span, "code pointer `fn (...)` cannot be `mut` or `once`", .{});
                const sig = try self.parseTypeExpr();
                _ = try self.parseOriginClause();
                _ = try self.expect(.r_paren);
                if (self.ast.types.items[sig.index()].kind == .impl_trait) {
                    const b = self.ast.types.items[sig.index()].kind.impl_trait.bounds[0];
                    if (!dyn) return self.mkTy(start, .{ .fn_ptr = .{ .params = b.fn_params.?, .ret = b.fn_ret } });
                    bounds = try self.ast.dupe(ast_mod.TypeBound, &.{b});
                }
            }
            for (bounds) |bound| {
                if (bound.fn_params != null) break;
            } else {
                if (dyn) try self.deferred(start, "non-callable dyn traits") else try self.err(start, "expected callable signature", .{});
            }
            return self.mkTy(start, if (dyn) .{ .dyn_trait = .{ .bounds = bounds } } else .{ .erased_fn = bounds });
        }
        if (self.wordAt(0, "Self")) if (self.subject) |id| {
            self.advance();
            return id;
        };
        const path = try self.parseTypePath();
        const args = if (self.isAt(.lt)) try self.parseTypeArgs() else &[_]ast_mod.TypeExprId{};
        if (path.len == 1 and args.len == 2 and std.mem.eql(u8, self.interner.resolve(path[0]), "Box")) try self.deferred(start, "Box<T, A>");
        return self.mkTy(start, .{ .named = .{ .path = path, .args = args } });
    }

    fn afterGroup(self: *const Parser, off: usize, open: TokenKind, close: TokenKind) ?usize {
        if (self.peekAt(off).kind != open) return null;
        var d: usize = 0;
        var i = off;
        while (true) : (i += 1) {
            const k = self.peekAt(i).kind;
            if (k == .eof or (open == .lt and (k == .semi or k == .l_brace or k == .r_brace))) return null;
            if (k == open) d += 1 else if (k == close) {
                if (d == 0) return null;
                d -= 1;
                if (d == 0) return i + 1;
            } else if (open == .lt and k == .shr) {
                if (d == 0) return null;
                if (d <= 2) return i + 1;
                d -= 2;
            }
        }
    }

    fn scanFor(self: *const Parser, target: TokenKind, track_angles: bool) ?usize {
        var d: usize = 0;
        var ad: usize = 0;
        var i: usize = 0;
        while (true) : (i += 1) switch (self.peekAt(i).kind) {
            .eof => return null,
            .l_paren, .l_bracket, .l_brace => d += 1,
            .r_paren, .r_bracket, .r_brace => if (d == 0) return null else {
                d -= 1;
            },
            .lt => if (track_angles) {
                ad += 1;
            },
            .gt => if (track_angles and ad > 0) {
                ad -= 1;
            },
            .shr => if (track_angles) {
                ad = if (ad >= 2) ad - 2 else 0;
            },
            else => |k| if (k == target and d == 0 and ad == 0) return i,
        };
    }

    fn startsTopLevelOp(self: *const Parser, is_binding: bool) bool {
        if (is_binding) switch (self.peek().kind) {
            .ident, .kw_mut, .amp, .l_paren, .int_lit, .float_lit, .kw_true, .kw_false, .char_lit, .string_lit => {},
            else => return false,
        };
        var d: usize = 0;
        var i: usize = 0;
        while (true) : (i += 1) switch (self.peekAt(i).kind) {
            .l_paren, .l_bracket => d += 1,
            .r_paren, .r_bracket => if (d == 0) return false else {
                d -= 1;
            },
            .eq => return is_binding and d == 0,
            .store, .plus_eq, .minus_eq, .star_eq, .slash_eq, .percent_eq => return !is_binding and d == 0,
            .eof, .l_brace, .r_brace => return false,
            .semi => if (d == 0) return false,
            else => {},
        };
    }

    fn hasTopLevelComma(self: *const Parser, open: TokenKind, close: TokenKind) bool {
        if (!self.isAt(open)) return false;
        if (self.peekAt(1).kind == close) return true;
        var d: usize = 0;
        var i: usize = 1;
        while (true) : (i += 1) switch (self.peekAt(i).kind) {
            .eof => return false,
            .l_paren, .l_bracket, .l_brace => d += 1,
            .r_paren, .r_bracket, .r_brace => if (d == 0) return false else {
                d -= 1;
            },
            .comma => if (d == 0) return true,
            else => {},
        };
    }

    fn checkStrictAsi(self: *Parser, prev_jump: bool, prev_expr: bool) ParseError!void {
        const next = self.peek();
        if (next.kind == .r_brace or next.kind == .eof) return;
        if (prev_jump) return self.err(next.span, "ambiguous newline after `return`/`break`; put the value on the same line or terminate with `;`", .{});
        if (self.startsTopLevelOp(true) or self.startsLambda() or self.startsTopLevelOp(false)) return;
        switch (next.kind) {
            .minus, .star, .amp => if (next.kind == .minus or (next.span.end < self.source.len and std.ascii.isWhitespace(self.source[next.span.end]))) try self.err(next.span, "ambiguous newline before `{s}`; put binary operators at the end of the previous line or terminate with `;`", .{self.text(next)}),
            .l_paren => if (!self.hasTopLevelComma(.l_paren, .r_paren)) try self.err(next.span, "ambiguous newline before `(`; keep call arguments on the same line or terminate the previous statement with `;`", .{}),
            .l_bracket => if (prev_expr and !self.hasTopLevelComma(.l_bracket, .r_bracket)) try self.err(next.span, "ambiguous newline before `[`; keep indexing on the same line or terminate the previous statement with `;`", .{}),
            else => {},
        }
    }

    fn beforeBlock(self: *Parser) void {
        if (self.peek().implicit and self.peekAt(1).kind == .l_brace) self.advance();
    }

    fn parseBlockExpr(self: *Parser) ParseError!ast_mod.ExprId {
        const start = self.peek().span;
        self.beforeBlock();
        _ = try self.expect(.l_brace);
        var stmts: std.ArrayList(ast_mod.StmtId) = .empty;
        defer stmts.deinit(self.gpa);
        var tail: ?ast_mod.ExprId = null;
        var prev_jump = false;
        var prev_expr = false;
        while (!self.isAt(.r_brace) and !self.isAt(.eof)) {
            if (stmts.items.len != 0) {
                const st = self.peek();
                if (try self.expect(.semi) and st.implicit) try self.checkStrictAsi(prev_jump, prev_expr);
            }
            while (self.eat(.semi)) {}
            if (self.isAt(.r_brace) or self.isAt(.eof)) break;
            prev_jump = false;
            prev_expr = false;
            const ssp = self.peek().span;
            if (self.isAt(.kw_fn)) if (try self.parseItem()) |iid| {
                try stmts.append(self.gpa, try self.ast.addStmt(self.gpa, .{ .span = Span.merge(ssp, self.peek().span), .kind = .{ .item_stmt = iid } }));
                continue;
            };
            // `mut x: T` with no `=`: an uninitialised place (rule 20).
            if (self.isAt(.kw_mut) and self.peekAt(1).kind == .ident and self.peekAt(2).kind == .colon and !self.startsTopLevelOp(true)) {
                const pat = try self.parsePattern();
                _ = try self.expect(.colon);
                const ty = try self.parseTypeExpr();
                try stmts.append(self.gpa, try self.ast.addStmt(self.gpa, .{ .span = Span.merge(ssp, self.peek().span), .kind = .{ .let_stmt = .{ .pattern = pat, .ty = ty, .init = null } } }));
                continue;
            }
            if (self.startsTopLevelOp(true)) {
                const pat = try self.parsePattern();
                const ty = if (self.eat(.colon)) try self.parseTypeExpr() else null;
                _ = try self.expect(.eq);
                try stmts.append(self.gpa, try self.ast.addStmt(self.gpa, .{ .span = Span.merge(ssp, self.peek().span), .kind = .{ .let_stmt = .{ .pattern = pat, .ty = ty, .init = try self.parseExpr() } } }));
                continue;
            }
            var expr = try self.parseExpr();
            if (binPrecedence(self.peek().kind)) |info| if (info.prec == 1) {
                self.advance();
                expr = try self.mkExpr(ssp, .{ .binary = .{ .op = info.op, .lhs = expr, .rhs = try self.parseExpr() } });
            };
            const has_semi = self.isAt(.semi);
            if (!has_semi and self.isAt(.r_brace)) {
                tail = expr;
                break;
            }
            const ek = self.ast.exprs.items[expr.index()].kind;
            prev_jump = (ek == .return_expr and ek.return_expr == null) or (ek == .break_expr and ek.break_expr == null);
            prev_expr = ek != .binary or switch (ek.binary.op) {
                .assign, .add_assign, .sub_assign, .mul_assign, .div_assign, .rem_assign => false,
                else => true,
            };
            try stmts.append(self.gpa, try self.ast.addStmt(self.gpa, .{ .span = Span.merge(ssp, self.peek().span), .kind = .{ .expr_stmt = .{ .expr = expr, .has_semi = has_semi } } }));
        }
        _ = try self.expect(.r_brace);
        return self.mkExpr(start, .{ .block = .{ .stmts = try self.ast.dupe(ast_mod.StmtId, stmts.items), .tail = tail } });
    }

    fn parseClosureParamOpt(self: *Parser) ParseError!?ast_mod.ClosureParam {
        return .{ .pattern = try self.parsePattern(), .ty = if (self.eat(.colon)) try self.parseTypeExpr() else null };
    }

    fn parseExpr(self: *Parser) ParseError!ast_mod.ExprId {
        if (!self.startsLambda()) return self.parseBinary(2);
        const start = self.peek().span;
        const move = self.eat(.kw_move);
        const params = if (self.eat(.l_paren)) try self.parseList(ast_mod.ClosureParam, .r_paren, .comma, parseClosureParamOpt) else try self.ast.dupe(ast_mod.ClosureParam, &.{(try self.parseClosureParamOpt()).?});
        _ = try self.expect(.arrow);
        return self.mkExpr(start, .{ .closure = .{ .is_move = move, .params = params, .ret_type = null, .body = try self.parseExpr() } });
    }

    fn startsLambda(self: *const Parser) bool {
        const off: usize = @intFromBool(self.isAt(.kw_move));
        if (self.peekAt(off).kind == .ident) return self.peekAt(off + 1).kind == .arrow;
        if (self.peekAt(off).kind != .l_paren) return false;
        const end = self.afterGroup(off, .l_paren, .r_paren) orelse return false;
        return self.peekAt(end).kind == .arrow;
    }

    fn binPrecedence(kind: TokenKind) ?struct { prec: u8, op: ast_mod.BinaryOp, right: bool = false } {
        return switch (kind) {
            .store => .{ .prec = 1, .op = .assign, .right = true },
            .plus_eq => .{ .prec = 1, .op = .add_assign, .right = true },
            .minus_eq => .{ .prec = 1, .op = .sub_assign, .right = true },
            .star_eq => .{ .prec = 1, .op = .mul_assign, .right = true },
            .percent_eq => .{ .prec = 1, .op = .rem_assign, .right = true },
            .slash_eq => .{ .prec = 1, .op = .div_assign, .right = true },
            .kw_or => .{ .prec = 2, .op = .log_or },
            .kw_and => .{ .prec = 3, .op = .log_and },
            .eq_eq => .{ .prec = 4, .op = .eq },
            .bang_eq => .{ .prec = 4, .op = .ne },
            .lt => .{ .prec = 4, .op = .lt },
            .lt_eq => .{ .prec = 4, .op = .le },
            .gt => .{ .prec = 4, .op = .gt },
            .gt_eq => .{ .prec = 4, .op = .ge },
            .pipe => .{ .prec = 6, .op = .bit_or },
            .caret => .{ .prec = 6, .op = .bit_xor },
            .amp => .{ .prec = 6, .op = .bit_and },
            .shl => .{ .prec = 8, .op = .shl },
            .shr => .{ .prec = 8, .op = .shr },
            .plus => .{ .prec = 9, .op = .add },
            .plus_percent => .{ .prec = 9, .op = .add_wrap },
            .plus_pipe => .{ .prec = 9, .op = .add_sat },
            .minus => .{ .prec = 9, .op = .sub },
            .minus_percent => .{ .prec = 9, .op = .sub_wrap },
            .minus_pipe => .{ .prec = 9, .op = .sub_sat },
            .star => .{ .prec = 10, .op = .mul },
            .star_percent => .{ .prec = 10, .op = .mul_wrap },
            .slash => .{ .prec = 10, .op = .div },
            .percent => .{ .prec = 10, .op = .rem },
            else => null,
        };
    }

    fn parseBinary(self: *Parser, min_prec: u8) ParseError!ast_mod.ExprId {
        const start = self.peek().span;
        var lhs = if (min_prec <= 4 and self.eat(.kw_not))
            try self.mkExpr(start, .{ .unary = .{ .op = .not, .operand = try self.parseBinary(4) } })
        else
            try self.parseUnary();
        var prev_bit: ?ast_mod.BinaryOp = null;
        while (true) {
            if (min_prec <= 5 and self.eat(.dot_dot)) {
                lhs = try self.mkExpr(self.ast.exprs.items[lhs.index()].span, .{ .range_expr = .{ .start = lhs, .end = try self.parseBinary(6) } });
                if (self.isAt(.dot_dot)) try self.err(self.peek().span, "range operators cannot be chained", .{});
                prev_bit = null;
                continue;
            }
            const info = binPrecedence(self.peek().kind) orelse break;
            if (info.prec < min_prec) break;
            if (info.prec == 6) {
                if (prev_bit != null and prev_bit.? != info.op) try self.err(self.peek().span, "mixed bitwise operators require parentheses", .{});
                prev_bit = info.op;
            } else prev_bit = null;
            // The lexer also sees these tokens closing generic argument lists.
            const angle = self.isAt(.gt) or self.isAt(.shr);
            self.advance();
            if (angle and self.peek().implicit) self.advance();
            const rhs = try self.parseBinary(if (info.right) info.prec else info.prec + 1);
            if (info.prec == 4) if (binPrecedence(self.peek().kind)) |n| if (n.prec == 4) try self.err(self.peek().span, "comparisons cannot be chained", .{});
            lhs = try self.ast.addExpr(self.gpa, .{ .span = Span.merge(self.ast.exprs.items[lhs.index()].span, self.ast.exprs.items[rhs.index()].span), .kind = .{ .binary = .{ .op = info.op, .lhs = lhs, .rhs = rhs } } });
        }
        return lhs;
    }

    fn parseUnary(self: *Parser) ParseError!ast_mod.ExprId {
        const start = self.peek().span;
        if (self.eat(.minus)) return self.mkExpr(start, .{ .unary = .{ .op = .neg, .operand = try self.parseUnary() } });
        if (self.eat(.star)) return self.mkExpr(start, .{ .unary = .{ .op = .deref, .operand = try self.parseUnary() } });
        if (self.eat(.amp)) return self.mkExpr(start, .{ .unary = .{ .op = if (self.eat(.kw_mut)) .ref_mut else if (self.eat(.kw_out)) .ref_out else .ref_shared, .operand = try self.parseUnary() } });
        return self.parsePostfix();
    }

    fn parsePostfix(self: *Parser) ParseError!ast_mod.ExprId {
        const is_self = self.wordAt(0, "Self");
        var expr = try self.parsePrimary();
        const head = expr;
        // Keep the enclosing type arguments even when the constructor has no result hint.
        if (is_self and self.subject != null and (self.ast.exprs.items[expr.index()].kind.path.len == 2 or !self.isAt(.dot))) {
            const sp = self.ast.exprs.items[expr.index()].span;
            const targs = if (self.eat(.colon_colon)) try self.parseTypeArgs() else &[_]ast_mod.TypeExprId{};
            if (self.eat(.l_paren)) {
                expr = try self.mkExpr(sp, .{ .call = .{ .callee = expr, .type_args = targs, .args = try self.parseList(ast_mod.ExprId, .r_paren, .comma, parseArgOpt) } });
            } else if (targs.len != 0) try self.err(sp, "expected constructor arguments", .{});
            expr = try self.mkExpr(sp, .{ .ascribe = .{ .expr = expr, .ty = self.subject.? } });
        }
        while (true) {
            const sp = self.ast.exprs.items[expr.index()].span;
            if (self.eat(.question)) {
                expr = try self.mkExpr(sp, .{ .try_op = expr });
            } else if (self.eat(.dot)) {
                const name = (try self.parseIdent()) orelse break;
                const targs = if (self.eat(.colon_colon)) try self.parseTypeArgs() else &[_]ast_mod.TypeExprId{};
                if (self.eat(.l_paren)) {
                    expr = try self.mkExpr(sp, .{ .method_call = .{ .subject = if (is_self and expr == head) self.subject else null, .receiver = expr, .method = name, .type_args = targs, .args = try self.parseList(ast_mod.ExprId, .r_paren, .comma, parseArgOpt) } });
                } else {
                    if (targs.len > 0) try self.err(self.peek().span, "expected `(` after method type arguments", .{});
                    expr = try self.mkExpr(sp, .{ .field = .{ .base = expr, .name = name } });
                }
            } else if (self.eat(.colon_colon)) {
                const targs = try self.parseTypeArgs();
                _ = try self.expect(.l_paren);
                expr = try self.mkExpr(sp, .{ .call = .{ .callee = expr, .type_args = targs, .args = try self.parseList(ast_mod.ExprId, .r_paren, .comma, parseArgOpt) } });
            } else if (self.eat(.l_paren)) {
                expr = try self.mkExpr(sp, .{ .call = .{ .callee = expr, .args = try self.parseList(ast_mod.ExprId, .r_paren, .comma, parseArgOpt) } });
            } else if (self.eat(.l_bracket)) {
                const args = try self.parseList(ast_mod.ExprId, .r_bracket, .comma, parseArgOpt);
                if (args.len == 0) try self.err(self.peek().span, "expected index", .{});
                expr = try self.mkExpr(sp, if (args.len == 1) .{ .index = .{ .base = expr, .idx = args[0] } } else .{ .multi_index = .{ .base = expr, .args = args } });
            } else break;
        }
        return expr;
    }

    fn integer(self: *Parser, token: Token) ParseError!u64 {
        const raw = self.text(token);
        const radix: u8 = if (std.ascii.startsWithIgnoreCase(raw, "0x")) 16 else if (std.ascii.startsWithIgnoreCase(raw, "0b")) 2 else 10;
        return std.fmt.parseInt(u64, if (radix == 10) raw else raw[2..], radix) catch {
            try self.err(token.span, "invalid or oversized integer literal", .{});
            return 0;
        };
    }

    fn parseArg(self: *Parser) ParseError!ast_mod.ExprId {
        const label = if (self.isAt(.ident) and self.peekAt(1).kind == .colon) blk: {
            const n = try self.parseIdent();
            self.advance();
            break :blk n;
        } else null;
        const v = try self.parseExpr();
        self.ast.exprs.items[v.index()].argument_label = label;
        return v;
    }

    fn parsePrimary(self: *Parser) ParseError!ast_mod.ExprId {
        const t = self.peek();
        switch (t.kind) {
            .float_lit => {
                self.advance();
                const v = std.fmt.parseFloat(f64, self.text(t)) catch {
                    try self.err(t.span, "invalid floating point literal", .{});
                    return self.ast.addExpr(self.gpa, .{ .span = t.span, .kind = .unit_lit });
                };
                return self.ast.addExpr(self.gpa, .{ .span = t.span, .kind = .{ .float_lit = v } });
            },
            .int_lit => {
                self.advance();
                return self.ast.addExpr(self.gpa, .{ .span = t.span, .kind = .{ .int_lit = try self.integer(t) } });
            },
            .kw_true, .kw_false => {
                self.advance();
                return self.ast.addExpr(self.gpa, .{ .span = t.span, .kind = .{ .bool_lit = t.kind == .kw_true } });
            },
            .string_lit => {
                self.advance();
                const raw = self.text(t);
                const buf = try self.gpa.alloc(u8, raw.len);
                defer self.gpa.free(buf);
                const n = unescape(raw[1 .. raw.len - 1], buf);
                return self.ast.addExpr(self.gpa, .{ .span = t.span, .kind = .{ .string_lit = try self.interner.intern(self.gpa, buf[0..n]) } });
            },
            .char_lit => {
                self.advance();
                const s = self.text(t);
                var buf: [4]u8 = undefined;
                const n = if (s.len >= 3 and s.len - 2 <= buf.len) unescape(s[1 .. s.len - 1], &buf) else 0;
                return self.ast.addExpr(self.gpa, .{ .span = t.span, .kind = .{ .char_lit = std.unicode.utf8Decode(buf[0..n]) catch unreachable } });
            },
            .l_brace => return self.parseBlockExpr(),
            .kw_unsafe => {
                self.advance();
                return self.mkExpr(t.span, .{ .unsafe_block = try self.parseBlockExpr() });
            },
            .kw_if => {
                self.advance();
                const cond = try self.parseBinary(2);
                const then_b = try self.parseBlockExpr();
                const else_b = if (self.eat(.kw_else)) (if (self.isAt(.kw_if)) try self.parsePrimary() else try self.parseBlockExpr()) else null;
                return self.mkExpr(t.span, .{ .if_expr = .{ .cond = cond, .then_branch = then_b, .else_branch = else_b } });
            },
            .kw_match => {
                self.advance();
                const scrut = try self.parseBinary(2);
                self.beforeBlock();
                _ = try self.expect(.l_brace);
                var arms: std.ArrayList(ast_mod.MatchArm) = .empty;
                defer arms.deinit(self.gpa);
                while (!self.isAt(.r_brace) and !self.isAt(.eof)) {
                    if (self.eat(.semi)) continue;
                    const asp = self.peek().span;
                    const pat = try self.parsePattern();
                    const guard = if (self.eat(.kw_if)) try self.parseBinary(2) else null;
                    _ = try self.expect(.arrow);
                    const body = try self.parseExpr();
                    if (!self.isAt(.r_brace)) _ = try self.expect(.semi);
                    try arms.append(self.gpa, .{ .pattern = pat, .guard = guard, .body = body, .span = Span.merge(asp, self.peek().span) });
                }
                _ = try self.expect(.r_brace);
                return self.mkExpr(t.span, .{ .match_expr = .{ .scrutinee = scrut, .arms = try self.ast.dupe(ast_mod.MatchArm, arms.items) } });
            },
            .kw_while => {
                self.advance();
                const c = try self.parseBinary(2);
                return self.mkExpr(t.span, .{ .while_expr = .{ .cond = c, .body = try self.parseBlockExpr() } });
            },
            .kw_loop => {
                self.advance();
                return self.mkExpr(t.span, .{ .loop_expr = try self.parseBlockExpr() });
            },
            .kw_for => {
                self.advance();
                const pat = try self.parsePattern();
                _ = try self.expect(.kw_in);
                const it = try self.parseBinary(2);
                return self.mkExpr(t.span, .{ .for_expr = .{ .pattern = pat, .iter = it, .body = try self.parseBlockExpr() } });
            },
            .kw_return, .kw_break => {
                self.advance();
                const val = if (!self.isAt(.semi) and !self.isAt(.r_brace) and !self.isAt(.comma)) try self.parseExpr() else null;
                return self.mkExpr(t.span, if (t.kind == .kw_return) .{ .return_expr = val } else .{ .break_expr = val });
            },
            .kw_continue => {
                self.advance();
                return self.ast.addExpr(self.gpa, .{ .span = t.span, .kind = .continue_expr });
            },
            .kw_become => {
                self.advance();
                return self.mkExpr(t.span, .{ .become_expr = try self.parseExpr() });
            },
            .l_paren => {
                self.advance();
                if (self.eat(.r_paren)) return self.mkExpr(t.span, .unit_lit);
                const first = try self.parseExpr();
                if (!self.eat(.comma)) {
                    _ = try self.expect(.r_paren);
                    return first;
                }
                return self.mkExpr(t.span, .{ .tuple_lit = try self.prependFirst(ast_mod.ExprId, first, try self.parseList(ast_mod.ExprId, .r_paren, .comma, parseExprOpt)) });
            },
            .l_bracket => {
                self.advance();
                if (!self.isAt(.r_bracket)) {
                    const first = try self.parseArg();
                    if (self.eat(.semi)) {
                        // `[x; N]`
                        const len = try self.parseExpr();
                        _ = try self.expect(.r_bracket);
                        return self.mkExpr(t.span, .{ .array_repeat = .{ .elem = first, .len = len } });
                    }
                    const rest: []const ast_mod.ExprId = if (self.eat(.comma)) try self.parseList(ast_mod.ExprId, .r_bracket, .comma, parseArgOpt) else blk: {
                        _ = try self.expect(.r_bracket);
                        break :blk &.{};
                    };
                    return self.mkExpr(t.span, .{ .array_lit = try self.prependFirst(ast_mod.ExprId, first, rest) });
                }
                return self.mkExpr(t.span, .{ .array_lit = try self.parseList(ast_mod.ExprId, .r_bracket, .comma, parseArgOpt) });
            },
            .ident => {
                var plist: std.ArrayList(SymbolId) = .empty;
                defer plist.deinit(self.gpa);
                if (self.wordAt(0, "Self") and self.peekAt(1).kind != .dot and self.peekAt(1).kind != .l_paren and self.peekAt(1).kind != .colon_colon) try self.err(t.span, "Self is not a value", .{});
                try plist.append(self.gpa, if (self.wordAt(0, "self")) try self.takeSymbol() else (try self.pathHead()).?);
                while (self.isAt(.dot) and self.peekAt(1).kind == .ident and std.ascii.isUpper(self.text(self.peekAt(1))[0])) {
                    self.advance();
                    try plist.append(self.gpa, (try self.parseIdent()).?);
                }
                const path = try self.ast.dupe(SymbolId, plist.items);
                const last = self.interner.resolve(path[path.len - 1]);
                if (std.ascii.isUpper(last[0]) and self.isAt(.l_brace) and self.peekAt(1).kind == .ident and self.peekAt(2).kind == .colon) {
                    // A control-flow block can start with a typed binding.
                    var body = self.*;
                    body.advance();
                    if (body.scanFor(.eq, false) == null) {
                        try self.err(self.peek().span, "use parentheses for construction: `{s}({s}: e)`", .{ last, self.text(self.peekAt(1)) });
                        if (self.afterGroup(0, .l_brace, .r_brace)) |end| self.pos += end;
                    }
                }
                return self.mkExpr(t.span, .{ .path = path });
            },
            else => {
                try self.err(t.span, "expected expression, found `{s}`", .{@tagName(t.kind)});
                self.advance();
                return self.ast.addExpr(self.gpa, .{ .span = t.span, .kind = .unit_lit });
            },
        }
    }

    fn parsePattern(self: *Parser) ParseError!ast_mod.PatternId {
        const start = self.peek().span;
        const first = try self.parseSinglePattern();
        if (!self.eat(.pipe)) return first;
        return self.mkPat(start, .{ .alternatives = try self.prependFirst(ast_mod.PatternId, first, try self.parseList(ast_mod.PatternId, null, .pipe, parseSinglePatOpt)) });
    }
    fn parseSinglePatOpt(self: *Parser) ParseError!?ast_mod.PatternId {
        return try self.parseSinglePattern();
    }

    fn parseSinglePattern(self: *Parser) ParseError!ast_mod.PatternId {
        const start = self.peek().span;
        if (self.eat(.amp)) return self.mkPat(start, .{ .borrow = .{ .exclusive = self.eat(.kw_mut), .name = (try self.parseName(false)) orelse .empty } });
        if (self.isAt(.char_lit) or self.isAt(.string_lit) or self.isAt(.float_lit)) return self.ast.addPattern(self.gpa, .{ .span = start, .kind = .{ .literal = try self.parsePrimary() } });
        if (self.wordAt(0, "_")) {
            self.advance();
            return self.ast.addPattern(self.gpa, .{ .span = start, .kind = .wildcard });
        }
        if (self.eat(.kw_mut)) return self.mkPat(start, .{ .ident = .{ .is_mut = true, .name = (try self.parseName(false)) orelse .empty } });
        if (self.isAt(.int_lit)) {
            const v = try self.integer(self.peek());
            self.advance();
            return self.ast.addPattern(self.gpa, .{ .span = start, .kind = .{ .int_lit = v } });
        }
        if (self.eat(.kw_true) or self.eat(.kw_false)) return self.ast.addPattern(self.gpa, .{ .span = start, .kind = .{ .bool_lit = self.tokens[self.pos - 1].kind == .kw_true } });
        if (self.eat(.l_paren)) return self.mkPat(start, .{ .tuple = try self.parseList(ast_mod.PatternId, .r_paren, .comma, parsePatOpt) });
        if (!self.isAt(.ident)) {
            try self.err(self.peek().span, "expected pattern", .{});
            self.advance();
            return self.ast.addPattern(self.gpa, .{ .span = start, .kind = .wildcard });
        }
        const head = (try self.pathHead()).?;
        const rest = if (self.eat(.dot)) try self.parseList(SymbolId, null, .dot, parseIdent) else &[_]SymbolId{};
        const path = try self.prependFirst(SymbolId, head, rest);
        const named = self.isAt(.l_paren) and (self.peekAt(2).kind == .colon or self.peekAt(1).kind == .dot_dot);
        if (!named and self.eat(.l_paren)) return self.mkPat(start, .{ .variant_tuple = .{ .path = path, .elems = try self.parseList(ast_mod.PatternId, .r_paren, .comma, parsePatOpt) } });
        if (named and self.eat(.l_paren)) {
            var fields: std.ArrayList(ast_mod.PatternField) = .empty;
            defer fields.deinit(self.gpa);
            while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
                if (self.eat(.dot_dot)) {
                    _ = self.eat(.comma);
                    break;
                }
                const fsp = self.peek().span;
                if (!self.isAt(.ident) or self.peekAt(1).kind != .colon)
                    try self.err(fsp, "cannot mix named and positional patterns", .{});
                const fname = (try self.parseIdent()) orelse break;
                try fields.append(self.gpa, .{ .name = fname, .pattern = if (self.eat(.colon)) try self.parsePattern() else null, .span = fsp });
                if (!self.eat(.comma)) break;
            }
            _ = try self.expect(.r_paren);
            return self.mkPat(start, .{ .struct_pat = .{ .path = path, .fields = try self.ast.dupe(ast_mod.PatternField, fields.items) } });
        }
        if (path.len == 1) {
            const s = self.interner.resolve(path[0]);
            if (s.len == 0 or !std.ascii.isUpper(s[0])) return self.ast.addPattern(self.gpa, .{ .span = start, .kind = .{ .ident = .{ .is_mut = false, .name = path[0] } } });
        }
        return self.ast.addPattern(self.gpa, .{ .span = start, .kind = .{ .path = path } });
    }
};

test "Parser parses v0.1.0 core language examples" {
    const gpa = std.testing.allocator;
    const sample =
        \\enum Tree<t> { Leaf, Node(Box<Tree<t>>, t, Box<Tree<t>>) }
        \\fn insert<t: Ord>(t: Box<Tree<t>>, x: t) -> Box<Tree<t>> {
        \\    match *t { Leaf -> box(Node(box(Leaf), x, box(Leaf))); Node(l, v, r) -> if x < v { box(Node(insert(l, x), v, r)) } else { box(Node(l, v, insert(r, x))) } }
        \\}
        \\fn longest(a: &str, b: &str) -> &str { if a.len() >= b.len() { a } else { b } }
        \\pub fn head<t>(v: &[t], log: &mut [u32]) -> &t from v { log[0] := 1; &v[0] }
        \\linear struct IrqOff { saved: usize }
        \\fn irq_save() -> IrqOff { IrqOff(saved: unsafe { arch.cli_save() }) }
        \\fn irq_restore(t: IrqOff) { IrqOff(saved: saved) = t; unsafe { arch.restore(saved) } }
        \\trait Iterator { fn next(&mut self) -> Option<u32> from *self }
        \\extern fn split_at_mut<t>(s: &mut [t], mid: usize) -> (&mut [t], &mut [t]) from disjoint *s
        \\extern struct Header { pub data: u8 }
        \\fn call_explicit(x: &mut u32) -> &mut u32 { id::<&mut u32>(x) }
    ;
    var interner = try base.Interner.init(gpa);
    defer interner.deinit(gpa);
    var diags: base.DiagnosticBag = .{};
    defer diags.deinit(gpa);
    var ast = try parseSource(gpa, .none, sample, &interner, &diags);
    defer ast.deinit(gpa);
    try std.testing.expect(!diags.hasErrors() and ast.top_level_items.items.len == 11);
}

test "Parser rejects removed v0.2 features, mixed bitwise ops, and ambiguous ASI" {
    const gpa = std.testing.allocator;
    var interner = try base.Interner.init(gpa);
    defer interner.deinit(gpa);
    for ([_][]const u8{
        "old_no_fn() {}",          "fn f() { let x = 1 }",                            "struct Old(u32)",                                "fn f[t](x: Vec[t]) {}",
        "fn f() = true || false",  "fn f() = 0 < 1 < 2",                              "extern fn f() {}",                               "static mut TICKS: u64 = 0",
        "late static CONFIG: u32", "fn f(a: u32, b: u32, c: u32) -> u32 = a | b & c", "fn f(a: u32, b: u32) -> u32 {\n x = a\n - b\n}", "fn f(a: u32) -> u32 {\n return\n a\n}",
        "fn f() {\n g()\n (1)\n}", "fn f() {\n arr\n [0]\n}",
    }) |source| {
        var diags: base.DiagnosticBag = .{};
        defer diags.deinit(gpa);
        var ast = try parseSource(gpa, .none, source, &interner, &diags);
        defer ast.deinit(gpa);
        try std.testing.expect(diags.hasErrors());
    }
}

test "Parser accepts parenthesized bitwise ops, same-op chaining, and unambiguous unary lines" {
    const gpa = std.testing.allocator;
    var interner = try base.Interner.init(gpa);
    defer interner.deinit(gpa);
    var diags: base.DiagnosticBag = .{};
    defer diags.deinit(gpa);
    var ast = try parseSource(gpa, .none, "fn ok(a: u32, b: u32, c: u32) -> u32 {\n x = a | b | c\n y = a | (b & c)\n r = &x\n *r\n}", &interner, &diags);
    defer ast.deinit(gpa);
    try std.testing.expect(!diags.hasErrors());
}
