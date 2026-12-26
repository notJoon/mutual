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

    fn peek(self: *const Parser) Token { return self.peekAt(0); }

    fn peekAt(self: *const Parser, offset: usize) Token {
        if (self.pending_gt) {
            if (offset == 0) return .{ .kind = .gt, .span = self.pending_gt_span };
            const idx = self.pos + offset - 1;
            return self.tokens[@min(idx, self.tokens.len - 1)];
        }
        return self.tokens[@min(self.pos + offset, self.tokens.len - 1)];
    }

    fn isAt(self: *const Parser, kind: TokenKind) bool { return self.peek().kind == kind; }

    fn advance(self: *Parser) void {
        if (self.pending_gt) self.pending_gt = false else if (self.pos + 1 < self.tokens.len) self.pos += 1;
    }

    fn eat(self: *Parser, kind: TokenKind) bool {
        if (!self.isAt(kind)) return false;
        self.advance();
        return true;
    }

    fn isAtGt(self: *const Parser) bool { return self.pending_gt or self.isAt(.gt) or self.isAt(.shr); }

    fn eatGt(self: *Parser) bool {
        if (self.pending_gt) {
            self.pending_gt = false;
            return true;
        }
        if (self.eat(.gt)) return true;
        if (self.isAt(.shr)) {
            const sp = self.peek().span;
            self.advance();
            self.pending_gt = true;
            self.pending_gt_span = .{ .file = sp.file, .start = sp.start + 1, .end = sp.end };
            return true;
        }
        return false;
    }

    fn expectGt(self: *Parser) ParseError!bool {
        if (self.eatGt()) return true;
        try self.err(self.peek().span, "expected `>`, found `{s}`", .{@tagName(self.peek().kind)});
        return false;
    }

    fn expect(self: *Parser, kind: TokenKind) ParseError!bool {
        if (self.eat(kind)) return true;
        try self.err(self.peek().span, "expected `{s}`, found `{s}`", .{ @tagName(kind), @tagName(self.peek().kind) });
        return false;
    }

    fn tokenText(self: *const Parser, t: Token) []const u8 { return self.source[t.span.start..t.span.end]; }

    fn parseIdent(self: *Parser) ParseError!?SymbolId {
        if (!self.isAt(.ident)) {
            try self.err(self.peek().span, "expected identifier", .{});
            return null;
        }
        const t = self.peek();
        self.advance();
        return try self.interner.intern(self.gpa, self.tokenText(t));
    }

    fn parseName(self: *Parser, upper: bool) ParseError!?SymbolId {
        const t = self.peek();
        const name = try self.parseIdent() orelse return null;
        if (std.ascii.isUpper(self.tokenText(t)[0]) != upper)
            try self.err(t.span, "expected {s} name", .{if (upper) "uppercase" else "lowercase"});
        return name;
    }

    fn wordAt(self: *const Parser, offset: usize, word: []const u8) bool {
        const t = self.peekAt(offset);
        return t.kind == .ident and std.mem.eql(u8, self.tokenText(t), word);
    }

    fn parseAttributes(self: *Parser) ParseError![]const ast_mod.Attribute {
        var list: std.ArrayList(ast_mod.Attribute) = .empty;
        defer list.deinit(self.gpa);
        while (self.eat(.at)) {
            const start = self.peek().span;
            const name = (try self.parseIdent()) orelse break;
            var args: std.ArrayList(ast_mod.ExprId) = .empty;
            defer args.deinit(self.gpa);
            var arg: ?SymbolId = null;
            if (self.eat(.l_paren)) {
                while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
                    const v = try self.parseExpr();
                    if (args.items.len == 0 and self.ast.exprs.items[v.index()].kind == .path and self.ast.exprs.items[v.index()].kind.path.len == 1)
                        arg = self.ast.exprs.items[v.index()].kind.path[0];
                    try args.append(self.gpa, v);
                    if (!self.eat(.comma)) break;
                }
                _ = try self.expect(.r_paren);
            }
            const end = self.peek().span;
            _ = self.eat(.semi);
            try list.append(self.gpa, .{ .name = name, .arg = arg, .args = try self.ast.dupe(ast_mod.ExprId, args.items), .span = Span.merge(start, end) });
        }
        return self.ast.dupe(ast_mod.Attribute, list.items);
    }

    fn parseItem(self: *Parser) ParseError!?ast_mod.ItemId {
        const start = self.peek().span;
        const attrs = try self.parseAttributes();
        const is_pub = self.eat(.kw_pub);

        if (self.eat(.kw_use))
            return try self.ast.addItem(self.gpa, .{ .span = Span.merge(start, self.peek().span), .kind = .{ .use_decl = try self.parseTypePath() } });
        if (self.isAt(.ident) and self.peekAt(1).kind == .colon) {
            const name = (try self.parseIdent()).?;
            self.advance();
            const ty = try self.parseTypeExpr();
            _ = try self.expect(.eq);
            const value = try self.parseExpr();
            const sp = Span.merge(start, self.peek().span);
            return try self.ast.addItem(self.gpa, .{ .span = sp, .kind = .{ .static_decl = .{ .span = sp, .is_pub = is_pub, .name = name, .ty = ty, .init = value } } });
        }
        if (self.isAt(.kw_fn) or (self.isAt(.kw_extern) and self.peekAt(1).kind == .kw_fn)) {
            const d = try self.parseFnDecl(is_pub, attrs, start, false);
            return try self.ast.addItem(self.gpa, .{ .span = d.span, .kind = .{ .fn_decl = d } });
        }
        if (self.isAt(.kw_copy) or self.isAt(.kw_type) or self.isAt(.kw_view) or self.isAt(.kw_linear) or self.isAt(.kw_pinned) or self.isAt(.kw_extern))
            return try self.parseTypeDecl(is_pub, attrs, start);
        if (self.isAt(.kw_trait)) {
            const d = try self.parseTraitDecl(is_pub, start);
            return try self.ast.addItem(self.gpa, .{ .span = d.span, .kind = .{ .trait_decl = d } });
        }
        if (self.isAt(.kw_instance)) {
            const d = try self.parseImplDecl(start);
            return try self.ast.addItem(self.gpa, .{ .span = d.span, .kind = .{ .impl_decl = d } });
        }
        if (self.isAt(.kw_static)) {
            const d = try self.parseStaticDecl(is_pub, start);
            return try self.ast.addItem(self.gpa, .{ .span = d.span, .kind = .{ .static_decl = d } });
        }
        if (self.isAt(.kw_alias)) {
            const d = try self.parseTypeAliasDecl(is_pub, start);
            return try self.ast.addItem(self.gpa, .{ .span = d.span, .kind = .{ .type_alias = d } });
        }
        return null;
    }

    fn parseBoundList(self: *Parser) ParseError![]const ast_mod.TypeBound {
        var list: std.ArrayList(ast_mod.TypeBound) = .empty;
        defer list.deinit(self.gpa);
        while (true) {
            try list.append(self.gpa, try self.parseTypeBound());
            if (!self.eat(.plus)) break;
        }
        return self.ast.dupe(ast_mod.TypeBound, list.items);
    }

    fn parseGenericParams(self: *Parser) ParseError![]const ast_mod.GenericParam {
        if (!self.eat(.lt)) return &.{};
        var params: std.ArrayList(ast_mod.GenericParam) = .empty;
        defer params.deinit(self.gpa);
        while (!self.isAtGt() and !self.isAt(.eof)) {
            const sp = self.peek().span;
            const name = (try self.parseName(false)) orelse break;
            const bounds = if (self.eat(.colon)) try self.parseBoundList() else &[_]ast_mod.TypeBound{};
            try params.append(self.gpa, .{ .name = name, .bounds = bounds, .span = Span.merge(sp, self.peek().span) });
            if (!self.eat(.comma)) break;
        }
        _ = try self.expectGt();
        return self.ast.dupe(ast_mod.GenericParam, params.items);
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
                var elems: std.ArrayList(ast_mod.TypeExprId) = .empty;
                defer elems.deinit(self.gpa);
                try elems.append(self.gpa, first);
                while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
                    try elems.append(self.gpa, try self.parseTypeExpr());
                    if (!self.eat(.comma)) break;
                }
                _ = try self.expect(.r_paren);
                _ = try self.expect(.arrow);
                return self.callableBound(try self.mkTy(start, .{ .tuple = try self.ast.dupe(ast_mod.TypeExprId, elems.items) }), try self.parseTypeExpr(), .ident, start);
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
        if (!relaxed and self.eat(.arrow))
            return self.callableBound(try self.mkTy(start, .{ .named = .{ .path = path, .args = args } }), try self.parseTypeExpr(), .ident, start);
        return .{ .relaxed = relaxed, .path = path, .args = args, .span = Span.merge(start, self.peek().span) };
    }

    fn parseWhere(self: *Parser, params: []const ast_mod.GenericParam) ParseError![]const ast_mod.GenericParam {
        if (!self.eat(.kw_where)) return params;
        const out = try self.ast.arena.allocator().dupe(ast_mod.GenericParam, params);
        while (true) {
            const sp = self.peek().span;
            const name = (try self.parseIdent()) orelse break;
            _ = try self.expect(.colon);
            const extra = try self.parseBoundList();
            for (out) |*p| if (p.name == name) {
                var all: std.ArrayList(ast_mod.TypeBound) = .empty;
                defer all.deinit(self.gpa);
                try all.appendSlice(self.gpa, p.bounds);
                try all.appendSlice(self.gpa, extra);
                p.bounds = try self.ast.dupe(ast_mod.TypeBound, all.items);
                break;
            } else {} else try self.diags.addError(self.gpa, .unresolved_name, sp, "unknown type parameter in where clause", .{});
            if (!self.eat(.comma)) break;
        }
        return out;
    }

    fn parseOriginClause(self: *Parser) ParseError!?[]const ast_mod.OriginExpr {
        if (!self.eat(.kw_from)) return null;
        var list: std.ArrayList(ast_mod.OriginExpr) = .empty;
        defer list.deinit(self.gpa);
        while (true) {
            const sp = self.peek().span;
            const is_disjoint = self.wordAt(0, "disjoint");
            if (is_disjoint) self.advance();
            const is_deref = self.eat(.star);
            const name = (try self.parseIdent()) orelse break;
            var fields: std.ArrayList(SymbolId) = .empty;
            defer fields.deinit(self.gpa);
            while (self.eat(.dot)) try fields.append(self.gpa, (try self.parseIdent()) orelse break);
            try list.append(self.gpa, .{ .fields = try self.ast.dupe(SymbolId, fields.items), .is_deref = is_deref, .is_disjoint = is_disjoint, .name = name, .span = Span.merge(sp, self.peek().span) });
            if (!self.eat(.comma)) break;
        }
        return try self.ast.dupe(ast_mod.OriginExpr, list.items);
    }

    fn parseFnDecl(self: *Parser, is_pub: bool, attrs: []const ast_mod.Attribute, start: Span, trait_method: bool) ParseError!ast_mod.FnDecl {
        const is_extern = self.eat(.kw_extern);
        _ = try self.expect(.kw_fn);
        const name = (try self.parseName(false)) orelse .empty;
        const generics = try self.parseGenericParams();
        _ = try self.expect(.l_paren);
        var params: std.ArrayList(ast_mod.FnParam) = .empty;
        defer params.deinit(self.gpa);
        while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
            const psp = self.peek().span;
            const mutable = self.eat(.kw_mut);
            const pname = (try self.parseName(false)) orelse break;
            _ = try self.expect(.colon);
            try params.append(self.gpa, .{ .name = pname, .is_mut = mutable, .ty = try self.parseTypeExpr(), .span = Span.merge(psp, self.peek().span) });
            if (!self.eat(.comma)) break;
        }
        _ = try self.expect(.r_paren);
        const ret_type = if (self.eat(.arrow)) try self.parseTypeExpr() else null;
        const from_clause = try self.parseOriginClause();
        const has_where = self.isAt(.kw_where);
        const constrained = try self.parseWhere(generics);
        if (has_where and self.isAt(.semi) and self.peekAt(1).kind == .l_brace) self.advance();

        var body: ?ast_mod.ExprId = null;
        if (!is_extern and self.isAt(.l_brace)) body = try self.parseBlockExpr() else if (!is_extern and self.eat(.eq)) body = try self.parseExpr() else if (!is_extern and !trait_method) try self.err(self.peek().span, "expected function body", .{});
        return .{ .is_pub = is_pub, .is_extern = is_extern, .attrs = attrs, .name = name, .generic_params = constrained, .params = try self.ast.dupe(ast_mod.FnParam, params.items), .ret_type = ret_type, .from_clause = from_clause, .body = body, .span = Span.merge(start, self.peek().span) };
    }

    fn parseTypeDecl(self: *Parser, is_pub: bool, attrs: []const ast_mod.Attribute, start: Span) ParseError!ast_mod.ItemId {
        var is_copy = false;
        var is_view = false;
        var is_linear = false;
        var is_pinned = false;
        var is_extern = false;
        while (true) {
            if (self.eat(.kw_copy)) is_copy = true else if (self.eat(.kw_view)) is_view = true else if (self.eat(.kw_linear)) is_linear = true else if (self.eat(.kw_pinned)) is_pinned = true else if (self.eat(.kw_extern)) is_extern = true else break;
        }
        _ = try self.expect(.kw_type);
        const name = (try self.parseName(true)) orelse .empty;
        const generics = try self.parseGenericParams();

        if (self.eat(.eq)) {
            _ = self.eat(.pipe);
            var variants: std.ArrayList(ast_mod.EnumVariant) = .empty;
            defer variants.deinit(self.gpa);
            while (!self.isAt(.r_brace) and !self.isAt(.eof)) {
                const vsp = self.peek().span;
                const vname = (try self.parseName(true)) orelse break;
                var payload: std.ArrayList(ast_mod.TypeExprId) = .empty;
                defer payload.deinit(self.gpa);
                var named: std.ArrayList(ast_mod.StructField) = .empty;
                defer named.deinit(self.gpa);
                if (self.eat(.l_paren)) {
                    while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
                        const sp = self.peek().span;
                        if (self.isAt(.ident) and self.peekAt(1).kind == .colon) {
                            const f = (try self.parseIdent()).?;
                            self.advance();
                            try named.append(self.gpa, .{ .is_pub = true, .name = f, .ty = try self.parseTypeExpr(), .span = sp });
                        } else try payload.append(self.gpa, try self.parseTypeExpr());
                        if (!self.eat(.comma) or self.isAt(.r_paren)) break;
                    }
                    _ = try self.expect(.r_paren);
                }
                try variants.append(self.gpa, .{ .name = vname, .payload_types = try self.ast.dupe(ast_mod.TypeExprId, payload.items), .named_fields = try self.ast.dupe(ast_mod.StructField, named.items), .span = Span.merge(vsp, self.peek().span) });
                if (!self.eat(.pipe)) break;
            }
            const sp = Span.merge(start, self.peek().span);
            return self.ast.addItem(self.gpa, .{ .span = sp, .kind = .{ .enum_decl = .{ .is_pub = is_pub, .attrs = attrs, .is_copy = is_copy, .is_view = is_view, .is_linear = is_linear, .is_pinned = is_pinned, .name = name, .generic_params = generics, .variants = try self.ast.dupe(ast_mod.EnumVariant, variants.items), .span = sp } } });
        }

        var fields: std.ArrayList(ast_mod.StructField) = .empty;
        defer fields.deinit(self.gpa);
        _ = try self.expect(.l_paren);
        while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
            const sp = self.peek().span;
            const field_pub = self.eat(.kw_pub);
            const has_name = self.isAt(.ident) and self.peekAt(1).kind == .colon;
            const fname = if (has_name) (try self.parseIdent()).? else SymbolId.empty;
            if (has_name) self.advance();
            try fields.append(self.gpa, .{ .is_pub = field_pub, .name = fname, .ty = try self.parseTypeExpr(), .span = sp });
            if (!self.eat(.comma) or self.isAt(.r_paren)) break;
        }
        _ = try self.expect(.r_paren);
        const sp = Span.merge(start, self.peek().span);
        return self.ast.addItem(self.gpa, .{ .span = sp, .kind = .{ .struct_decl = .{ .is_pub = is_pub, .attrs = attrs, .is_copy = is_copy, .is_view = is_view, .is_linear = is_linear, .is_pinned = is_pinned, .is_extern = is_extern, .name = name, .generic_params = generics, .fields = try self.ast.dupe(ast_mod.StructField, fields.items), .span = sp } } });
    }

    fn parseTraitDecl(self: *Parser, is_pub: bool, start: Span) ParseError!ast_mod.TraitDecl {
        _ = try self.expect(.kw_trait);
        const name = (try self.parseName(true)) orelse .empty;
        const generics = try self.parseGenericParams();
        _ = try self.expect(.l_brace);
        var assoc: std.ArrayList(ast_mod.AssocTypeDecl) = .empty;
        defer assoc.deinit(self.gpa);
        var methods: std.ArrayList(ast_mod.FnDecl) = .empty;
        defer methods.deinit(self.gpa);
        while (!self.isAt(.r_brace) and !self.isAt(.eof)) {
            if (self.eat(.semi)) continue;
            if (self.eat(.kw_type)) {
                const asp = self.peek().span;
                const aname = (try self.parseIdent()) orelse break;
                const blist = if (self.eat(.colon)) try self.parseBoundList() else &[_]ast_mod.TypeBound{};
                const def_ty = if (self.eat(.eq)) try self.parseTypeExpr() else null;
                if (!self.isAt(.r_brace)) _ = try self.expect(.semi);
                try assoc.append(self.gpa, .{ .name = aname, .bounds = blist, .default_ty = def_ty, .span = Span.merge(asp, self.peek().span) });
            } else {
                const msp = self.peek().span;
                const mattrs = try self.parseAttributes();
                const before = self.pos;
                try methods.append(self.gpa, try self.parseFnDecl(false, mattrs, msp, true));
                if (self.pos == before) self.advance();
            }
        }
        _ = try self.expect(.r_brace);
        return .{ .is_pub = is_pub, .name = name, .generic_params = generics, .assoc_types = try self.ast.dupe(ast_mod.AssocTypeDecl, assoc.items), .methods = try self.ast.dupe(ast_mod.FnDecl, methods.items), .span = Span.merge(start, self.peek().span) };
    }

    fn parseImplDecl(self: *Parser, start: Span) ParseError!ast_mod.ImplDecl {
        _ = try self.expect(.kw_instance);
        const generics = try self.parseGenericParams();
        const first_ty = try self.parseTypeExpr();
        var target_type = first_ty;
        switch (self.ast.types.items[first_ty.index()].kind) {
            .named => |ref| if (ref.args.len != 0) { target_type = ref.args[0]; } else try self.err(start, "instance requires a type argument", .{}),
            else => try self.err(start, "expected trait name", .{}),
        }
        const constrained = try self.parseWhere(generics);
        _ = try self.expect(.l_brace);
        var assoc: std.ArrayList(ast_mod.AssocTypeBinding) = .empty;
        defer assoc.deinit(self.gpa);
        var methods: std.ArrayList(ast_mod.FnDecl) = .empty;
        defer methods.deinit(self.gpa);
        while (!self.isAt(.r_brace) and !self.isAt(.eof)) {
            if (self.eat(.semi)) continue;
            if (self.eat(.kw_type)) {
                const asp = self.peek().span;
                const aname = (try self.parseIdent()) orelse break;
                _ = try self.expect(.eq);
                const aty = try self.parseTypeExpr();
                if (!self.isAt(.r_brace)) _ = try self.expect(.semi);
                try assoc.append(self.gpa, .{ .name = aname, .ty = aty, .span = asp });
            } else {
                const msp = self.peek().span;
                const mattrs = try self.parseAttributes();
                const before = self.pos;
                try methods.append(self.gpa, try self.parseFnDecl(false, mattrs, msp, false));
                if (self.pos == before) self.advance();
            }
        }
        _ = try self.expect(.r_brace);
        return .{ .generic_params = constrained, .trait_ref = first_ty, .target_type = target_type, .assoc_types = try self.ast.dupe(ast_mod.AssocTypeBinding, assoc.items), .methods = try self.ast.dupe(ast_mod.FnDecl, methods.items), .span = Span.merge(start, self.peek().span) };
    }

    fn parseStaticDecl(self: *Parser, is_pub: bool, start: Span) ParseError!ast_mod.StaticDecl {
        _ = try self.expect(.kw_static);
        if (self.eat(.kw_mut)) try self.err(start, "`static mut` is not supported in v0.1.0; use immutable `static` with `IrqLock<T>` or `Mutex<T>`", .{});
        const name = (try self.parseName(true)) orelse .empty;
        _ = try self.expect(.colon);
        const ty = try self.parseTypeExpr();
        _ = try self.expect(.eq);
        return .{ .is_pub = is_pub, .name = name, .ty = ty, .init = try self.parseExpr(), .span = Span.merge(start, self.peek().span) };
    }

    fn parseTypeAliasDecl(self: *Parser, is_pub: bool, start: Span) ParseError!ast_mod.TypeAliasDecl {
        _ = try self.expect(.kw_alias);
        const name = (try self.parseName(true)) orelse .empty;
        const generics = try self.parseGenericParams();
        _ = try self.expect(.eq);
        return .{ .is_pub = is_pub, .name = name, .generic_params = generics, .target = try self.parseTypeExpr(), .span = Span.merge(start, self.peek().span) };
    }

    fn parseTypePath(self: *Parser) ParseError![]const SymbolId {
        var parts: std.ArrayList(SymbolId) = .empty;
        defer parts.deinit(self.gpa);
        while (true) {
            try parts.append(self.gpa, (try self.parseIdent()) orelse break);
            if (!self.eat(.dot)) break;
        }
        return self.ast.dupe(SymbolId, parts.items);
    }

    fn parseTypeExpr(self: *Parser) ParseError!ast_mod.TypeExprId {
        const start = self.peek().span;
        const access = self.peek().kind;
        const qualified = self.eat(.kw_mut) or self.eat(.kw_once);
        const input = try self.parseViewType();
        if (!qualified and !self.isAt(.arrow)) return input;
        _ = try self.expect(.arrow);
        const bound = try self.callableBound(input, try self.parseTypeExpr(), access, start);
        return self.mkTy(start, .{ .impl_trait = .{ .bounds = try self.ast.dupe(ast_mod.TypeBound, &.{bound}) } });
    }

    fn callableBound(self: *Parser, input: ast_mod.TypeExprId, ret: ast_mod.TypeExprId, access: TokenKind, span: Span) ParseError!ast_mod.TypeBound {
        const name = try self.interner.intern(self.gpa, switch (access) { .kw_mut => "FnMut", .kw_once => "FnOnce", else => "Fn" });
        return .{ .span = span, .path = try self.ast.dupe(SymbolId, &.{name}), .fn_ret = ret, .fn_params = switch (self.ast.types.items[input.index()].kind) {
            .unit => &.{},
            .tuple => |es| es,
            else => try self.ast.dupe(ast_mod.TypeExprId, &.{input}),
        } };
    }

    fn parseViewType(self: *Parser) ParseError!ast_mod.TypeExprId {
        const start = self.peek().span;
        if (self.eat(.amp)) {
            const rk: ast_mod.RefKind = if (self.eat(.kw_mut)) .exclusive else if (self.eat(.kw_out)) .out else .shared;
            return self.mkTy(start, .{ .ref_ty = .{ .kind = rk, .inner = try self.parseViewType() } });
        }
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
        if (self.eat(.l_paren)) {
            if (self.eat(.r_paren)) return self.mkTy(start, .unit);
            var elems: std.ArrayList(ast_mod.TypeExprId) = .empty;
            defer elems.deinit(self.gpa);
            while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
                try elems.append(self.gpa, try self.parseTypeExpr());
                if (!self.eat(.comma)) break;
            }
            _ = try self.expect(.r_paren);
            return self.mkTy(start, .{ .tuple = try self.ast.dupe(ast_mod.TypeExprId, elems.items) });
        }
        if (self.isAt(.kw_dyn) or self.isAt(.kw_fn)) {
            const dynamic = self.eat(.kw_dyn);
            if (!dynamic) self.advance();
            var bounds: std.ArrayList(ast_mod.TypeBound) = .empty;
            defer bounds.deinit(self.gpa);
            var from_clause: ?[]const ast_mod.OriginExpr = null;
            if (!self.eat(.l_paren)) {
                try bounds.append(self.gpa, try self.parseTypeBound());
            } else if (self.hasTopLevelPlusInParens()) {
                try bounds.appendSlice(self.gpa, try self.parseBoundList());
                _ = try self.expect(.r_paren);
            } else {
                if (!dynamic and (self.isAt(.kw_mut) or self.isAt(.kw_once)))
                    try self.err(self.peek().span, "code pointer `fn (...)` cannot be `mut` or `once`", .{});
                const sig = try self.parseTypeExpr();
                from_clause = try self.parseOriginClause();
                _ = try self.expect(.r_paren);
                if (self.ast.types.items[sig.index()].kind == .impl_trait) {
                    const b = self.ast.types.items[sig.index()].kind.impl_trait.bounds[0];
                    if (!dynamic) return self.mkTy(start, .{ .fn_ptr = .{ .params = b.fn_params.?, .ret = b.fn_ret, .from_clause = from_clause } });
                    try bounds.append(self.gpa, b);
                } else try self.err(start, "expected callable signature", .{});
            }
            const items = try self.ast.dupe(ast_mod.TypeBound, bounds.items);
            return self.mkTy(start, if (dynamic) .{ .dyn_trait = .{ .bounds = items, .from_clause = from_clause } } else .{ .erased_fn = items });
        }
        const path = try self.parseTypePath();
        const args = if (self.isAt(.lt)) try self.parseTypeArgs() else &[_]ast_mod.TypeExprId{};
        return self.mkTy(start, .{ .named = .{ .path = path, .args = args } });
    }

    fn parseTypeArgs(self: *Parser) ParseError![]const ast_mod.TypeExprId {
        _ = try self.expect(.lt);
        var args: std.ArrayList(ast_mod.TypeExprId) = .empty;
        defer args.deinit(self.gpa);
        while (!self.isAtGt() and !self.isAt(.eof)) {
            const t = self.peek();
            const ty = if (self.eat(.int_lit)) try self.ast.addType(self.gpa, .{ .span = t.span, .kind = .{ .int_arg = try self.integer(t) } }) else try self.parseTypeExpr();
            try args.append(self.gpa, ty);
            if (!self.eat(.comma)) break;
        }
        _ = try self.expectGt();
        return self.ast.dupe(ast_mod.TypeExprId, args.items);
    }

    fn afterGroup(self: *const Parser, offset: usize, open: TokenKind, close: TokenKind) ?usize {
        var depth: usize = 0;
        var i = offset;
        while (true) : (i += 1) {
            const k = self.peekAt(i).kind;
            if (k == .eof) return null;
            if (k == open) depth += 1 else if (k == close) {
                depth -= 1;
                if (depth == 0) return i + 1;
            }
        }
    }

    fn startsTopLevelOp(self: *const Parser, is_binding: bool) bool {
        if (is_binding) switch (self.peek().kind) {
            .ident, .kw_mut, .amp, .l_paren, .int_lit, .float_lit, .kw_true, .kw_false, .char_lit, .string_lit => {},
            else => return false,
        };
        var depth: usize = 0;
        var i: usize = 0;
        while (true) : (i += 1) switch (self.peekAt(i).kind) {
            .l_paren, .l_bracket => depth += 1,
            .r_paren, .r_bracket => if (depth == 0) return false else { depth -= 1; },
            .eq => return is_binding and depth == 0,
            .store, .plus_eq, .minus_eq, .star_eq, .slash_eq, .percent_eq => return !is_binding and depth == 0,
            .eof, .l_brace, .r_brace => return false,
            .semi => if (depth == 0) return false,
            else => {},
        };
    }

    fn hasTopLevelComma(self: *const Parser, open: TokenKind, close: TokenKind) bool {
        if (!self.isAt(open)) return false;
        if (self.peekAt(1).kind == close) return true;
        var depth: usize = 0;
        var i: usize = 1;
        while (true) : (i += 1) switch (self.peekAt(i).kind) {
            .eof => return false,
            .l_paren, .l_bracket, .l_brace => depth += 1,
            .r_paren, .r_bracket, .r_brace => if (depth == 0) return false else { depth -= 1; },
            .comma => if (depth == 0) return true,
            else => {},
        };
    }

    fn hasWhitespaceAfter(self: *const Parser, t: Token) bool {
        return t.span.end < self.source.len and std.ascii.isWhitespace(self.source[t.span.end]);
    }

    fn hasTopLevelPlusInParens(self: *const Parser) bool {
        var pd: usize = 0;
        var ad: usize = 0;
        var bd: usize = 0;
        var i: usize = 0;
        while (true) : (i += 1) switch (self.peekAt(i).kind) {
            .eof => return false,
            .l_paren => pd += 1,
            .r_paren => if (pd == 0) return false else { pd -= 1; },
            .l_bracket => bd += 1,
            .r_bracket => if (bd > 0) { bd -= 1; },
            .lt => ad += 1,
            .gt => if (ad > 0) { ad -= 1; },
            .shr => ad = if (ad >= 2) ad - 2 else 0,
            .plus => if (pd == 0 and ad == 0 and bd == 0) return true,
            else => {},
        };
    }

    fn afterAngleGroup(self: *const Parser, offset: usize) ?usize {
        if (self.peekAt(offset).kind != .lt) return null;
        var depth: usize = 0;
        var i = offset;
        while (true) : (i += 1) switch (self.peekAt(i).kind) {
            .eof, .semi, .l_brace, .r_brace => return null,
            .lt => depth += 1,
            .gt => {
                if (depth == 0) return null;
                depth -= 1;
                if (depth == 0) return i + 1;
            },
            .shr => {
                if (depth == 0) return null;
                if (depth <= 2) return i + 1;
                depth -= 2;
            },
            else => {},
        };
    }

    fn checkStrictAsi(self: *Parser, prev_jump_no_val: bool, prev_expr_stmt: bool) ParseError!void {
        const next = self.peek();
        if (next.kind == .r_brace or next.kind == .eof) return;
        if (prev_jump_no_val) return self.err(next.span, "ambiguous newline after `return`/`break`; put the value on the same line or terminate with `;`", .{});
        if (self.startsTopLevelOp(true) or self.startsLambda() or self.startsTopLevelOp(false)) return;
        switch (next.kind) {
            .minus, .star, .amp => if (self.hasWhitespaceAfter(next)) try self.err(next.span, "ambiguous newline before `{s}`; put binary operators at the end of the previous line or terminate with `;`", .{self.tokenText(next)}),
            .l_paren => if (!self.hasTopLevelComma(.l_paren, .r_paren)) try self.err(next.span, "ambiguous newline before `(`; keep call arguments on the same line or terminate the previous statement with `;`", .{}),
            .l_bracket => if (prev_expr_stmt and !self.hasTopLevelComma(.l_bracket, .r_bracket)) try self.err(next.span, "ambiguous newline before `[`; keep indexing on the same line or terminate the previous statement with `;`", .{}),
            else => {},
        }
    }

    fn parseBlockExpr(self: *Parser) ParseError!ast_mod.ExprId {
        const start = self.peek().span;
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
            if (self.isAt(.kw_fn)) {
                if (try self.parseItem()) |item_id| {
                    try stmts.append(self.gpa, try self.ast.addStmt(self.gpa, .{ .span = Span.merge(ssp, self.peek().span), .kind = .{ .item_stmt = item_id } }));
                    continue;
                }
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
            prev_expr = ek != .binary or switch (ek.binary.op) { .assign, .add_assign, .sub_assign, .mul_assign, .div_assign, .rem_assign => false, else => true };
            try stmts.append(self.gpa, try self.ast.addStmt(self.gpa, .{ .span = Span.merge(ssp, self.peek().span), .kind = .{ .expr_stmt = .{ .expr = expr, .has_semi = has_semi } } }));
        }
        _ = try self.expect(.r_brace);
        return self.mkExpr(start, .{ .block = .{ .stmts = try self.ast.dupe(ast_mod.StmtId, stmts.items), .tail = tail } });
    }

    fn parseExpr(self: *Parser) ParseError!ast_mod.ExprId {
        if (!self.startsLambda()) return self.parseBinary(2);
        const start = self.peek().span;
        const move = self.eat(.kw_move);
        const wrapped = self.eat(.l_paren);
        var params: std.ArrayList(ast_mod.ClosureParam) = .empty;
        defer params.deinit(self.gpa);
        while (!self.isAt(.r_paren)) {
            const sp = self.peek().span;
            const kind = self.ast.patterns.items[(try self.parsePattern()).index()].kind;
            const ty = if (self.eat(.colon)) try self.parseTypeExpr() else null;
            try params.append(self.gpa, .{ .span = sp, .name = if (kind == .ident) kind.ident.name else .empty, .ty = ty });
            if (!wrapped or !self.eat(.comma)) break;
        }
        if (wrapped) _ = try self.expect(.r_paren);
        _ = try self.expect(.arrow);
        return self.mkExpr(start, .{ .closure = .{ .is_move = move, .params = try self.ast.dupe(ast_mod.ClosureParam, params.items), .ret_type = null, .body = try self.parseExpr() } });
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
            .eq_eq => .{ .prec = 4, .op = .eq }, .bang_eq => .{ .prec = 4, .op = .ne },
            .lt => .{ .prec = 4, .op = .lt }, .lt_eq => .{ .prec = 4, .op = .le },
            .gt => .{ .prec = 4, .op = .gt }, .gt_eq => .{ .prec = 4, .op = .ge },
            .pipe => .{ .prec = 6, .op = .bit_or }, .caret => .{ .prec = 6, .op = .bit_xor }, .amp => .{ .prec = 6, .op = .bit_and },
            .shl => .{ .prec = 8, .op = .shl }, .shr => .{ .prec = 8, .op = .shr },
            .plus => .{ .prec = 9, .op = .add }, .plus_percent => .{ .prec = 9, .op = .add_wrap }, .plus_pipe => .{ .prec = 9, .op = .add_sat },
            .minus => .{ .prec = 9, .op = .sub }, .minus_percent => .{ .prec = 9, .op = .sub_wrap }, .minus_pipe => .{ .prec = 9, .op = .sub_sat },
            .star => .{ .prec = 10, .op = .mul }, .star_percent => .{ .prec = 10, .op = .mul_wrap },
            .slash => .{ .prec = 10, .op = .div }, .percent => .{ .prec = 10, .op = .rem },
            else => null,
        };
    }

    fn parseBinary(self: *Parser, min_prec: u8) ParseError!ast_mod.ExprId {
        var lhs = try self.parseUnary();
        var prev_bit: ?ast_mod.BinaryOp = null;
        while (true) {
            if (min_prec <= 5 and self.eat(.dot_dot)) {
                const rhs = try self.parseBinary(6);
                lhs = try self.mkExpr(self.ast.exprs.items[lhs.index()].span, .{ .range_expr = .{ .start = lhs, .end = rhs } });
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
            self.advance();
            const rhs = try self.parseBinary(if (info.right) info.prec else info.prec + 1);
            if (info.prec == 4) if (binPrecedence(self.peek().kind)) |n| if (n.prec == 4) try self.err(self.peek().span, "comparisons cannot be chained", .{});
            lhs = try self.ast.addExpr(self.gpa, .{ .span = Span.merge(self.ast.exprs.items[lhs.index()].span, self.ast.exprs.items[rhs.index()].span), .kind = .{ .binary = .{ .op = info.op, .lhs = lhs, .rhs = rhs } } });
        }
        return lhs;
    }

    fn parseUnary(self: *Parser) ParseError!ast_mod.ExprId {
        const start = self.peek().span;
        if (self.eat(.minus)) return self.mkExpr(start, .{ .unary = .{ .op = .neg, .operand = try self.parseUnary() } });
        if (self.eat(.kw_not)) return self.mkExpr(start, .{ .unary = .{ .op = .not, .operand = try self.parseBinary(4) } });
        if (self.eat(.star)) return self.mkExpr(start, .{ .unary = .{ .op = .deref, .operand = try self.parseUnary() } });
        if (self.eat(.amp)) {
            const op: ast_mod.UnaryOp = if (self.eat(.kw_mut)) .ref_mut else if (self.eat(.kw_out)) .ref_out else .ref_shared;
            return self.mkExpr(start, .{ .unary = .{ .op = op, .operand = try self.parseUnary() } });
        }
        return self.parsePostfix();
    }

    fn parsePostfix(self: *Parser) ParseError!ast_mod.ExprId {
        var expr = try self.parsePrimary();
        while (true) {
            const sp = self.ast.exprs.items[expr.index()].span;
            if (self.eat(.question)) {
                expr = try self.mkExpr(sp, .{ .try_op = expr });
            } else if (self.eat(.dot)) {
                const name = (try self.parseIdent()) orelse break;
                const targs = if (self.eat(.colon_colon)) try self.parseTypeArgs() else &[_]ast_mod.TypeExprId{};
                if (self.eat(.l_paren)) {
                    expr = try self.mkExpr(sp, .{ .method_call = .{ .receiver = expr, .method = name, .type_args = targs, .args = try self.parseArgList(.r_paren) } });
                } else {
                    if (targs.len > 0) try self.err(self.peek().span, "expected `(` after method type arguments", .{});
                    expr = try self.mkExpr(sp, .{ .field = .{ .base = expr, .name = name } });
                }
            } else if (self.eat(.colon_colon)) {
                const targs = try self.parseTypeArgs();
                _ = try self.expect(.l_paren);
                expr = try self.mkExpr(sp, .{ .call = .{ .callee = expr, .type_args = targs, .args = try self.parseArgList(.r_paren) } });
            } else if (self.eat(.l_paren)) {
                expr = try self.mkExpr(sp, .{ .call = .{ .callee = expr, .args = try self.parseArgList(.r_paren) } });
            } else if (self.eat(.l_bracket)) {
                const args = try self.parseArgList(.r_bracket);
                if (args.len == 0) try self.err(self.peek().span, "expected index", .{});
                expr = try self.mkExpr(sp, if (args.len == 1) .{ .index = .{ .base = expr, .idx = args[0] } } else .{ .multi_index = .{ .base = expr, .args = args } });
            } else break;
        }
        return expr;
    }

    fn integer(self: *Parser, token: Token) ParseError!u64 {
        const raw = self.tokenText(token);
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

    fn parseArgList(self: *Parser, close: TokenKind) ParseError![]const ast_mod.ExprId {
        var args: std.ArrayList(ast_mod.ExprId) = .empty;
        defer args.deinit(self.gpa);
        while (!self.isAt(close) and !self.isAt(.eof)) {
            try args.append(self.gpa, try self.parseArg());
            if (!self.eat(.comma)) break;
        }
        _ = try self.expect(close);
        return self.ast.dupe(ast_mod.ExprId, args.items);
    }

    fn parsePrimary(self: *Parser) ParseError!ast_mod.ExprId {
        const t = self.peek();
        switch (t.kind) {
            .float_lit => {
                self.advance();
                const v = std.fmt.parseFloat(f64, self.tokenText(t)) catch {
                    try self.err(t.span, "invalid floating point literal", .{});
                    return self.ast.addExpr(self.gpa, .{ .span = t.span, .kind = .unit_lit });
                };
                return self.ast.addExpr(self.gpa, .{ .span = t.span, .kind = .{ .float_lit = v } });
            },
            .int_lit => { self.advance(); return self.ast.addExpr(self.gpa, .{ .span = t.span, .kind = .{ .int_lit = try self.integer(t) } }); },
            .kw_true, .kw_false => { self.advance(); return self.ast.addExpr(self.gpa, .{ .span = t.span, .kind = .{ .bool_lit = t.kind == .kw_true } }); },
            .string_lit => { self.advance(); return self.ast.addExpr(self.gpa, .{ .span = t.span, .kind = .{ .string_lit = try self.interner.intern(self.gpa, self.tokenText(t)) } }); },
            .char_lit => { self.advance(); const txt = self.tokenText(t); return self.ast.addExpr(self.gpa, .{ .span = t.span, .kind = .{ .char_lit = if (txt.len >= 3) txt[1] else 0 } }); },
            .l_brace => return self.parseBlockExpr(),
            .kw_unsafe => { self.advance(); return self.mkExpr(t.span, .{ .unsafe_block = try self.parseBlockExpr() }); },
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
            .kw_while => { self.advance(); const c = try self.parseBinary(2); return self.mkExpr(t.span, .{ .while_expr = .{ .cond = c, .body = try self.parseBlockExpr() } }); },
            .kw_loop => { self.advance(); return self.mkExpr(t.span, .{ .loop_expr = try self.parseBlockExpr() }); },
            .kw_for => {
                self.advance();
                const pat = try self.parsePattern();
                _ = try self.expect(.kw_in);
                const iter = try self.parseBinary(2);
                return self.mkExpr(t.span, .{ .for_expr = .{ .pattern = pat, .iter = iter, .body = try self.parseBlockExpr() } });
            },
            .kw_return, .kw_break => {
                self.advance();
                const val = if (!self.isAt(.semi) and !self.isAt(.r_brace) and !self.isAt(.comma)) try self.parseExpr() else null;
                return self.mkExpr(t.span, if (t.kind == .kw_return) .{ .return_expr = val } else .{ .break_expr = val });
            },
            .kw_continue => { self.advance(); return self.ast.addExpr(self.gpa, .{ .span = t.span, .kind = .continue_expr }); },
            .kw_become => { self.advance(); return self.mkExpr(t.span, .{ .become_expr = try self.parseExpr() }); },
            .l_paren => {
                self.advance();
                if (self.eat(.r_paren)) return self.mkExpr(t.span, .unit_lit);
                const first = try self.parseExpr();
                if (!self.eat(.comma)) {
                    _ = try self.expect(.r_paren);
                    return first;
                }
                var elems: std.ArrayList(ast_mod.ExprId) = .empty;
                defer elems.deinit(self.gpa);
                try elems.append(self.gpa, first);
                while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
                    try elems.append(self.gpa, try self.parseExpr());
                    if (!self.eat(.comma)) break;
                }
                _ = try self.expect(.r_paren);
                return self.mkExpr(t.span, .{ .tuple_lit = try self.ast.dupe(ast_mod.ExprId, elems.items) });
            },
            .l_bracket => { self.advance(); return self.mkExpr(t.span, .{ .array_lit = try self.parseArgList(.r_bracket) }); },
            .ident => {
                var plist: std.ArrayList(SymbolId) = .empty;
                defer plist.deinit(self.gpa);
                try plist.append(self.gpa, (try self.parseIdent()).?);
                while (self.isAt(.dot) and self.peekAt(1).kind == .ident and std.ascii.isUpper(self.tokenText(self.peekAt(1))[0])) {
                    self.advance();
                    try plist.append(self.gpa, (try self.parseIdent()).?);
                }
                const last = self.interner.resolve(plist.items[plist.items.len - 1]);
                const is_upper = last.len > 0 and std.ascii.isUpper(last[0]);
                const path = try self.ast.dupe(SymbolId, plist.items);
                var targs: []const ast_mod.TypeExprId = &.{};
                var is_named = false;
                if (is_upper and self.isAt(.colon_colon)) {
                    if (self.afterAngleGroup(1)) |ag| if (self.peekAt(ag).kind == .l_paren and self.peekAt(ag + 1).kind == .ident and self.peekAt(ag + 2).kind == .colon) {
                        self.advance();
                        targs = try self.parseTypeArgs();
                        is_named = true;
                    };
                } else if (is_upper and self.isAt(.l_paren) and self.peekAt(1).kind == .ident and self.peekAt(2).kind == .colon) is_named = true;
                if (is_named) {
                    self.advance();
                    var fields: std.ArrayList(ast_mod.StructFieldInit) = .empty;
                    defer fields.deinit(self.gpa);
                    while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
                        const fsp = self.peek().span;
                        const fname = (try self.parseIdent()) orelse break;
                        const fval = if (self.eat(.colon)) try self.parseExpr() else try self.ast.addExpr(self.gpa, .{ .span = fsp, .kind = .{ .path = try self.ast.dupe(SymbolId, &.{fname}) } });
                        try fields.append(self.gpa, .{ .name = fname, .value = fval, .span = fsp });
                        if (!self.eat(.comma)) break;
                    }
                    _ = try self.expect(.r_paren);
                    return self.mkExpr(t.span, .{ .struct_lit = .{ .path = path, .type_args = targs, .fields = try self.ast.dupe(ast_mod.StructFieldInit, fields.items) } });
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
        if (!self.isAt(.pipe)) return first;
        var alts: std.ArrayList(ast_mod.PatternId) = .empty;
        defer alts.deinit(self.gpa);
        try alts.append(self.gpa, first);
        while (self.eat(.pipe)) try alts.append(self.gpa, try self.parseSinglePattern());
        return self.mkPat(start, .{ .alternatives = try self.ast.dupe(ast_mod.PatternId, alts.items) });
    }

    fn parsePatternList(self: *Parser) ParseError![]const ast_mod.PatternId {
        var elems: std.ArrayList(ast_mod.PatternId) = .empty;
        defer elems.deinit(self.gpa);
        while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
            try elems.append(self.gpa, try self.parsePattern());
            if (!self.eat(.comma)) break;
        }
        _ = try self.expect(.r_paren);
        return self.ast.dupe(ast_mod.PatternId, elems.items);
    }

    fn parseSinglePattern(self: *Parser) ParseError!ast_mod.PatternId {
        const start = self.peek().span;
        if (self.eat(.amp)) return self.mkPat(start, .{ .borrow = .{ .exclusive = self.eat(.kw_mut), .name = (try self.parseIdent()) orelse .empty } });
        if (self.isAt(.char_lit) or self.isAt(.string_lit) or self.isAt(.float_lit)) return self.ast.addPattern(self.gpa, .{ .span = start, .kind = .{ .literal = try self.parsePrimary() } });
        if (self.wordAt(0, "_")) { self.advance(); return self.ast.addPattern(self.gpa, .{ .span = start, .kind = .wildcard }); }
        if (self.eat(.kw_mut)) return self.mkPat(start, .{ .ident = .{ .is_mut = true, .name = (try self.parseIdent()) orelse .empty } });
        if (self.isAt(.int_lit)) { const v = try self.integer(self.peek()); self.advance(); return self.ast.addPattern(self.gpa, .{ .span = start, .kind = .{ .int_lit = v } }); }
        if (self.eat(.kw_true)) return self.ast.addPattern(self.gpa, .{ .span = start, .kind = .{ .bool_lit = true } });
        if (self.eat(.kw_false)) return self.ast.addPattern(self.gpa, .{ .span = start, .kind = .{ .bool_lit = false } });
        if (self.eat(.l_paren)) return self.mkPat(start, .{ .tuple = try self.parsePatternList() });
        if (!self.isAt(.ident)) {
            try self.err(self.peek().span, "expected pattern", .{});
            self.advance();
            return self.ast.addPattern(self.gpa, .{ .span = start, .kind = .wildcard });
        }
        const path = try self.parseTypePath();
        const named = self.isAt(.l_paren) and (self.peekAt(2).kind == .colon or self.peekAt(1).kind == .dot_dot);
        if (!named and self.eat(.l_paren)) return self.mkPat(start, .{ .variant_tuple = .{ .path = path, .elems = try self.parsePatternList() } });
        if (named and self.eat(.l_paren)) {
            var fields: std.ArrayList(ast_mod.PatternField) = .empty;
            defer fields.deinit(self.gpa);
            var has_rest = false;
            while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
                if (self.eat(.dot_dot)) {
                    has_rest = true;
                    _ = self.eat(.comma);
                    break;
                }
                const fsp = self.peek().span;
                const fname = (try self.parseIdent()) orelse break;
                const sub = if (self.eat(.colon)) try self.parsePattern() else null;
                try fields.append(self.gpa, .{ .name = fname, .pattern = sub, .span = fsp });
                if (!self.eat(.comma)) break;
            }
            _ = try self.expect(.r_paren);
            return self.mkPat(start, .{ .struct_pat = .{ .path = path, .fields = try self.ast.dupe(ast_mod.PatternField, fields.items), .has_rest = has_rest } });
        }
        if (path.len == 1) {
            const text = self.interner.resolve(path[0]);
            if (text.len == 0 or !std.ascii.isUpper(text[0]))
                return self.ast.addPattern(self.gpa, .{ .span = start, .kind = .{ .ident = .{ .is_mut = false, .name = path[0] } } });
        }
        return self.ast.addPattern(self.gpa, .{ .span = start, .kind = .{ .path = path } });
    }
};

test "Parser parses v0.1.0 core language examples" {
    const gpa = std.testing.allocator;
    const sample =
        \\type Tree<t> = Leaf | Node(Box<Tree<t>>, t, Box<Tree<t>>)
        \\fn insert<t: Ord>(t: Box<Tree<t>>, x: t) -> Box<Tree<t>> {
        \\    match *t {
        \\        Leaf -> box(Node(box(Leaf), x, box(Leaf)))
        \\        Node(l, v, r) ->
        \\            if x < v { box(Node(insert(l, x), v, r)) }
        \\            else { box(Node(l, v, insert(r, x))) }
        \\    }
        \\}
        \\fn longest(a: &str, b: &str) -> &str {
        \\    if a.len() >= b.len() { a } else { b }
        \\}
        \\pub fn head<t>(v: &Vec<t>, log: &mut Vec<u32>) -> &t from v {
        \\    log.push(1)
        \\    &v[0]
        \\}
        \\linear type IrqOff(saved: usize)
        \\fn irq_save() -> IrqOff { IrqOff(saved: unsafe { arch.cli_save() }) }
        \\fn irq_restore(t: IrqOff) { IrqOff(saved: saved) = t; unsafe { arch.restore(saved) } }
        \\trait Iterator<t> {
        \\    type Item: ?Escape
        \\    fn next(it: &mut t) -> Option<Item> from *it
        \\}
        \\extern fn split_at_mut<t>(s: &mut [t], mid: usize) -> (&mut [t], &mut [t]) from disjoint *s
        \\extern type Uart16550(
        \\    pub data: Reg<u8, RW>,
        \\    pub ier: Reg<u8, RW>,
        \\    _pad: [u8; 3],
        \\    pub lsr: Reg<u8, RO>,
        \\)
        \\fn call_explicit(x: &mut u32) -> &mut u32 {
        \\    id::<&mut u32>(x)
        \\}
    ;
    var interner = try base.Interner.init(gpa);
    defer interner.deinit(gpa);
    var diags: base.DiagnosticBag = .{};
    defer diags.deinit(gpa);
    var ast = try parseSource(gpa, .none, sample, &interner, &diags);
    defer ast.deinit(gpa);
    try std.testing.expect(!diags.hasErrors());
    try std.testing.expectEqual(@as(usize, 11), ast.top_level_items.items.len);
}

test "Parser rejects removed v0.2 features, mixed bitwise ops, and ambiguous ASI" {
    const gpa = std.testing.allocator;
    var interner = try base.Interner.init(gpa);
    defer interner.deinit(gpa);
    for ([_][]const u8{
        "old_no_fn() {}", "fn f() { let x = 1 }", "struct Old { x: u32 }", "fn f[t](x: Vec[t]) {}",
        "fn f() = true && false", "fn f() = 0 < 1 < 2", "extern fn f() {}", "static mut TICKS: u64 = 0",
        "late static CONFIG: u32", "fn f(a: u32, b: u32, c: u32) -> u32 = a | b & c",
        "fn f(a: u32, b: u32) -> u32 {\n x = a\n - b\n}", "fn f(a: u32) -> u32 {\n return\n a\n}",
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
