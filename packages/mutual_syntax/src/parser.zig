const std = @import("std");
const base = @import("mutual_base");
const tok = @import("token.zig");
const lex_mod = @import("lexer.zig");
const ast_mod = @import("ast.zig");

const Span = base.Span;
const FileId = base.FileId;
const SymbolId = base.SymbolId;
const Interner = base.Interner;
const DiagnosticBag = base.DiagnosticBag;

const Token = tok.Token;
const TokenKind = tok.TokenKind;
const Ast = ast_mod.Ast;

pub const ParseError = error{OutOfMemory};

pub fn parseSource(
    gpa: std.mem.Allocator,
    file: FileId,
    source: []const u8,
    interner: *Interner,
    diags: *DiagnosticBag,
) ParseError!Ast {
    var lexer = lex_mod.Lexer.init(file, source);
    const tokens = try lexer.tokenizeAll(gpa);
    defer gpa.free(tokens);

    var p = Parser{
        .gpa = gpa,
        .source = source,
        .tokens = tokens,
        .interner = interner,
        .diags = diags,
        .ast = Ast.init(gpa),
    };
    errdefer p.ast.deinit(gpa);

    while (!p.isAt(.eof)) {
        if (p.eat(.semi)) continue;
        const before = p.pos;
        if (try p.parseItem()) |id| {
            try p.ast.top_level_items.append(gpa, id);
            if (!p.isAt(.eof)) _ = try p.expect(.semi);
        } else if (p.pos == before) {
            try p.diags.addError(gpa, .syntax_error, p.peek().span, "unexpected token at top level", .{});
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
    interner: *Interner,
    diags: *DiagnosticBag,
    ast: Ast,

    fn peek(self: *const Parser) Token {
        if (self.pending_gt) return .{ .kind = .gt, .span = self.pending_gt_span };
        if (self.pos >= self.tokens.len) return self.tokens[self.tokens.len - 1];
        return self.tokens[self.pos];
    }

    fn peekAt(self: *const Parser, offset: usize) Token {
        if (self.pending_gt) {
            if (offset == 0) return .{ .kind = .gt, .span = self.pending_gt_span };
            const idx = self.pos + offset - 1;
            if (idx >= self.tokens.len) return self.tokens[self.tokens.len - 1];
            return self.tokens[idx];
        }
        const idx = self.pos + offset;
        if (idx >= self.tokens.len) return self.tokens[self.tokens.len - 1];
        return self.tokens[idx];
    }

    fn isAt(self: *const Parser, kind: TokenKind) bool {
        return self.peek().kind == kind;
    }

    fn advance(self: *Parser) void {
        if (self.pending_gt) {
            self.pending_gt = false;
            return;
        }
        if (self.pos + 1 < self.tokens.len) self.pos += 1;
    }

    fn eat(self: *Parser, kind: TokenKind) bool {
        if (self.isAt(kind)) {
            self.advance();
            return true;
        }
        return false;
    }

    /// Consume a closing `>` in generic parameter/argument lists, splitting `>>` (`.shr`) if needed.
    fn isAtGt(self: *const Parser) bool {
        return self.pending_gt or self.isAt(.gt) or self.isAt(.shr);
    }

    fn eatGt(self: *Parser) bool {
        if (self.pending_gt) {
            self.pending_gt = false;
            return true;
        }
        if (self.isAt(.gt)) {
            self.advance();
            return true;
        }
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
        try self.diags.addError(
            self.gpa,
            .syntax_error,
            self.peek().span,
            "expected `>`, found `{s}`",
            .{@tagName(self.peek().kind)},
        );
        return false;
    }

    fn expect(self: *Parser, kind: TokenKind) ParseError!bool {
        if (self.eat(kind)) return true;
        try self.diags.addError(
            self.gpa,
            .syntax_error,
            self.peek().span,
            "expected `{s}`, found `{s}`",
            .{ @tagName(kind), @tagName(self.peek().kind) },
        );
        return false;
    }

    fn tokenText(self: *const Parser, t: Token) []const u8 {
        return self.source[t.span.start..t.span.end];
    }

    fn internToken(self: *Parser, t: Token) ParseError!SymbolId {
        return try self.interner.intern(self.gpa, self.tokenText(t));
    }

    fn parseIdent(self: *Parser) ParseError!?SymbolId {
        if (self.isAt(.ident)) {
            const t = self.peek();
            self.advance();
            return try self.internToken(t);
        }
        try self.diags.addError(self.gpa, .syntax_error, self.peek().span, "expected identifier", .{});
        return null;
    }

    fn parseName(self: *Parser, upper: bool) ParseError!?SymbolId {
        const token = self.peek();
        const name = try self.parseIdent() orelse return null;
        if (std.ascii.isUpper(self.tokenText(token)[0]) != upper) {
            try self.diags.addError(self.gpa, .syntax_error, token.span, "expected {s} name", .{if (upper) "uppercase" else "lowercase"});
        }
        return name;
    }

    fn wordAt(self: *const Parser, offset: usize, word: []const u8) bool {
        const t = self.peekAt(offset);
        return t.kind == .ident and std.mem.eql(u8, self.tokenText(t), word);
    }

    fn parseAttributes(self: *Parser) ParseError![]const ast_mod.Attribute {
        var list: std.ArrayList(ast_mod.Attribute) = .empty;
        defer list.deinit(self.gpa);

        while (self.isAt(.at)) {
            const start = self.peek().span;
            self.advance();
            const name = (try self.parseIdent()) orelse break;
            var args: std.ArrayList(ast_mod.ExprId) = .empty;
            defer args.deinit(self.gpa);
            var arg: ?SymbolId = null;
            if (self.eat(.l_paren)) {
                while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
                    const value = try self.parseExpr();
                    if (args.items.len == 0 and self.ast.exprs.items[value.index()].kind == .path) {
                        const path = self.ast.exprs.items[value.index()].kind.path;
                        if (path.len == 1) arg = path[0];
                    }
                    try args.append(self.gpa, value);
                    if (!self.eat(.comma)) break;
                }
                _ = try self.expect(.r_paren);
            }
            const end = self.peek().span;
            _ = self.eat(.semi);
            try list.append(self.gpa, .{
                .name = name,
                .arg = arg,
                .args = try self.ast.dupe(ast_mod.ExprId, args.items),
                .span = Span.merge(start, end),
            });
        }
        return try self.ast.dupe(ast_mod.Attribute, list.items);
    }

    fn parseItem(self: *Parser) ParseError!?ast_mod.ItemId {
        const start_span = self.peek().span;
        const attrs = try self.parseAttributes();
        const is_pub = self.eat(.kw_pub);

        if (self.eat(.kw_use)) {
            const path = try self.parseTypePath();
            return try self.ast.addItem(self.gpa, .{ .span = Span.merge(start_span, self.peek().span), .kind = .{ .use_decl = path } });
        }
        if (self.isAt(.ident) and self.peekAt(1).kind == .colon) {
            const name = (try self.parseIdent()).?;
            self.advance();
            const ty = try self.parseTypeExpr();
            _ = try self.expect(.eq);
            const value = try self.parseExpr();
            const span = Span.merge(start_span, self.peek().span);
            return try self.ast.addItem(self.gpa, .{ .span = span, .kind = .{ .static_decl = .{ .span = span, .is_pub = is_pub, .name = name, .ty = ty, .init = value } } });
        }

        if (self.isAt(.kw_fn) or (self.isAt(.kw_extern) and self.peekAt(1).kind == .kw_fn)) {
            const decl = try self.parseFnDecl(is_pub, attrs, start_span, false);
            return try self.ast.addItem(self.gpa, .{ .span = decl.span, .kind = .{ .fn_decl = decl } });
        }

        if (self.isAt(.kw_copy) or self.isAt(.kw_type) or self.isAt(.kw_view) or self.isAt(.kw_linear) or
            self.isAt(.kw_pinned) or self.isAt(.kw_extern))
        {
            return try self.parseTypeDecl(is_pub, attrs, start_span);
        }

        if (self.isAt(.kw_trait)) {
            const decl = try self.parseTraitDecl(is_pub, start_span);
            return try self.ast.addItem(self.gpa, .{ .span = decl.span, .kind = .{ .trait_decl = decl } });
        }

        if (self.isAt(.kw_instance)) {
            const decl = try self.parseImplDecl(start_span);
            return try self.ast.addItem(self.gpa, .{ .span = decl.span, .kind = .{ .impl_decl = decl } });
        }

        if (self.isAt(.kw_static)) {
            const decl = try self.parseStaticDecl(is_pub, start_span);
            return try self.ast.addItem(self.gpa, .{ .span = decl.span, .kind = .{ .static_decl = decl } });
        }

        if (self.isAt(.kw_alias)) {
            const decl = try self.parseTypeAliasDecl(is_pub, start_span);
            return try self.ast.addItem(self.gpa, .{ .span = decl.span, .kind = .{ .type_alias = decl } });
        }

        return null;
    }

    fn parseGenericParams(self: *Parser) ParseError![]const ast_mod.GenericParam {
        if (!self.eat(.lt)) return &.{};
        var params: std.ArrayList(ast_mod.GenericParam) = .empty;
        defer params.deinit(self.gpa);

        while (!self.isAtGt() and !self.isAt(.eof)) {
            const sp = self.peek().span;
            const name = (try self.parseName(false)) orelse break;
            var bounds_list: std.ArrayList(ast_mod.TypeBound) = .empty;
            defer bounds_list.deinit(self.gpa);
            if (self.eat(.colon)) {
                while (true) {
                    try bounds_list.append(self.gpa, try self.parseTypeBound());
                    if (!self.eat(.plus)) break;
                }
            }
            const end_sp = self.peek().span;
            try params.append(self.gpa, .{
                .name = name,
                .bounds = try self.ast.dupe(ast_mod.TypeBound, bounds_list.items),
                .span = Span.merge(sp, end_sp),
            });
            if (!self.eat(.comma)) break;
        }
        _ = try self.expectGt();
        return try self.ast.dupe(ast_mod.GenericParam, params.items);
    }

    fn parseTypeBound(self: *Parser) ParseError!ast_mod.TypeBound {
        const start = self.peek().span;
        // Support both parenthesized `(mut a -> b)` and unparenthesized `mut &a -> ()`, `once &mut t -> r`, `a -> b`!
        if (self.isAt(.kw_mut) or self.isAt(.kw_once) or self.isAt(.amp) or self.isAt(.star) or self.isAt(.l_bracket)) {
            const sig = try self.parseTypeExpr();
            switch (self.ast.types.items[sig.index()].kind) {
                .impl_trait => |callable| return callable.bounds[0],
                else => try self.diags.addError(self.gpa, .syntax_error, start, "expected a callable bound", .{}),
            }
            return .{ .span = start, .path = &.{} };
        }
        if (self.eat(.l_paren)) {
            // Check if this is `() -> r` or `(a, b) -> r` vs `(mut a -> b)`
            if (self.isAt(.r_paren)) {
                self.advance();
                if (self.eat(.arrow)) {
                    const unit_ty = try self.ast.addType(self.gpa, .{ .span = start, .kind = .unit });
                    return try self.callableBound(unit_ty, try self.parseTypeExpr(), .ident, start);
                }
                try self.diags.addError(self.gpa, .syntax_error, start, "expected a callable bound", .{});
                return .{ .span = start, .path = &.{} };
            }
            const sig = try self.parseTypeExpr();
            if (self.eat(.comma)) {
                var elems: std.ArrayList(ast_mod.TypeExprId) = .empty;
                defer elems.deinit(self.gpa);
                try elems.append(self.gpa, sig);
                while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
                    try elems.append(self.gpa, try self.parseTypeExpr());
                    if (!self.eat(.comma)) break;
                }
                _ = try self.expect(.r_paren);
                _ = try self.expect(.arrow);
                const tup = try self.ast.addType(self.gpa, .{ .span = start, .kind = .{ .tuple = try self.ast.dupe(ast_mod.TypeExprId, elems.items) } });
                return try self.callableBound(tup, try self.parseTypeExpr(), .ident, start);
            }
            _ = try self.expect(.r_paren);
            if (self.eat(.arrow)) {
                return try self.callableBound(sig, try self.parseTypeExpr(), .ident, start);
            }
            switch (self.ast.types.items[sig.index()].kind) {
                .impl_trait => |callable| return callable.bounds[0],
                else => try self.diags.addError(self.gpa, .syntax_error, start, "expected a callable bound", .{}),
            }
            return .{ .span = start, .path = &.{} };
        }
        const relaxed = self.eat(.question);
        const path = try self.parseTypePath();
        var args: []const ast_mod.TypeExprId = &.{};

        if (self.isAt(.lt)) args = try self.parseTypeArgs();
        if (!relaxed and self.eat(.arrow)) {
            const input = try self.ast.addType(self.gpa, .{
                .span = Span.merge(start, self.peek().span),
                .kind = .{ .named = .{ .path = path, .args = args } },
            });
            return try self.callableBound(input, try self.parseTypeExpr(), .ident, start);
        }
        return .{
            .relaxed = relaxed,
            .path = path,
            .args = args,
            .span = Span.merge(start, self.peek().span),
        };
    }

    fn parseWhere(self: *Parser, params: []const ast_mod.GenericParam) ParseError![]const ast_mod.GenericParam {
        if (!self.eat(.kw_where)) return params;
        const constrained = try self.ast.arena.allocator().dupe(ast_mod.GenericParam, params);
        while (true) {
            const span = self.peek().span;
            const name = (try self.parseIdent()) orelse break;
            _ = try self.expect(.colon);
            var bounds: std.ArrayList(ast_mod.TypeBound) = .empty;
            defer bounds.deinit(self.gpa);
            for (constrained) |param| {
                if (param.name == name) try bounds.appendSlice(self.gpa, param.bounds);
            }
            while (true) {
                try bounds.append(self.gpa, try self.parseTypeBound());
                if (!self.eat(.plus)) break;
            }
            for (constrained) |*param| {
                if (param.name == name) {
                    param.bounds = try self.ast.dupe(ast_mod.TypeBound, bounds.items);
                    break;
                }
            } else try self.diags.addError(self.gpa, .unresolved_name, span, "unknown type parameter in where clause", .{});
            if (!self.eat(.comma)) break;
        }
        return constrained;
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
            try list.append(self.gpa, .{
                .fields = try self.ast.dupe(SymbolId, fields.items),
                .is_deref = is_deref,
                .is_disjoint = is_disjoint,
                .name = name,
                .span = Span.merge(sp, self.peek().span),
            });
            if (!self.eat(.comma)) break;
        }
        return try self.ast.dupe(ast_mod.OriginExpr, list.items);
    }

    fn parseFnDecl(self: *Parser, is_pub: bool, attrs: []const ast_mod.Attribute, start_span: Span, trait_method: bool) ParseError!ast_mod.FnDecl {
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
            const pty = try self.parseTypeExpr();
            try params.append(self.gpa, .{
                .name = pname,
                .is_mut = mutable,
                .ty = pty,
                .span = Span.merge(psp, self.peek().span),
            });
            if (!self.eat(.comma)) break;
        }
        _ = try self.expect(.r_paren);

        var ret_type: ?ast_mod.TypeExprId = null;
        if (self.eat(.arrow)) {
            ret_type = try self.parseTypeExpr();
        }
        const from_clause = try self.parseOriginClause();
        const has_where = self.isAt(.kw_where);
        const constrained = try self.parseWhere(generics);
        if (has_where and self.isAt(.semi) and self.peekAt(1).kind == .l_brace) self.advance();

        var body: ?ast_mod.ExprId = null;
        if (!is_extern and self.isAt(.l_brace)) {
            body = try self.parseBlockExpr();
        } else if (!is_extern and self.eat(.eq)) {
            body = try self.parseExpr();
        } else if (!is_extern and !trait_method) {
            try self.diags.addError(self.gpa, .syntax_error, self.peek().span, "expected function body", .{});
        }

        return .{
            .is_pub = is_pub,
            .is_extern = is_extern,
            .attrs = attrs,
            .name = name,
            .generic_params = constrained,
            .params = try self.ast.dupe(ast_mod.FnParam, params.items),
            .ret_type = ret_type,
            .from_clause = from_clause,
            .body = body,
            .span = Span.merge(start_span, self.peek().span),
        };
    }

    fn parseTypeDecl(self: *Parser, is_pub: bool, attrs: []const ast_mod.Attribute, start_span: Span) ParseError!ast_mod.ItemId {
        var is_copy = false;
        var is_view = false;
        var is_linear = false;
        var is_pinned = false;
        var is_extern = false;
        while (true) {
            if (self.eat(.kw_copy)) {
                is_copy = true;
            } else if (self.eat(.kw_view)) {
                is_view = true;
            } else if (self.eat(.kw_linear)) {
                is_linear = true;
            } else if (self.eat(.kw_pinned)) {
                is_pinned = true;
            } else if (self.eat(.kw_extern)) {
                is_extern = true;
            } else break;
        }
        _ = try self.expect(.kw_type);
        const name = (try self.parseName(true)) orelse .empty;
        const generics = try self.parseGenericParams();

        if (self.eat(.eq)) {
            _ = self.eat(.pipe);
            var decl = try self.parseVariants(is_pub, attrs, start_span, name, generics);
            decl.is_copy = is_copy;
            decl.is_view = is_view;
            decl.is_linear = is_linear;
            decl.is_pinned = is_pinned;
            return try self.ast.addItem(self.gpa, .{ .span = decl.span, .kind = .{ .enum_decl = decl } });
        }
        var fields: std.ArrayList(ast_mod.StructField) = .empty;
        defer fields.deinit(self.gpa);

        _ = try self.expect(.l_paren);
        while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
            const span = self.peek().span;
            const field_pub = self.eat(.kw_pub);
            const name_field = self.isAt(.ident) and self.peekAt(1).kind == .colon;
            const field_name = if (name_field) (try self.parseIdent()).? else SymbolId.empty;
            if (name_field) self.advance();
            const ty = try self.parseTypeExpr();
            try fields.append(self.gpa, .{ .is_pub = field_pub, .name = field_name, .ty = ty, .span = span });
            if (!self.eat(.comma) or self.isAt(.r_paren)) break;
        }
        _ = try self.expect(.r_paren);

        const decl: ast_mod.StructDecl = .{
            .is_pub = is_pub,
            .attrs = attrs,
            .is_copy = is_copy,
            .is_view = is_view,
            .is_linear = is_linear,
            .is_pinned = is_pinned,
            .is_extern = is_extern,
            .name = name,
            .generic_params = generics,
            .fields = try self.ast.dupe(ast_mod.StructField, fields.items),
            .span = Span.merge(start_span, self.peek().span),
        };
        return try self.ast.addItem(self.gpa, .{ .span = decl.span, .kind = .{ .struct_decl = decl } });
    }

    fn parseVariants(self: *Parser, is_pub: bool, attrs: []const ast_mod.Attribute, start_span: Span, name: SymbolId, generics: []const ast_mod.GenericParam) ParseError!ast_mod.EnumDecl {
        var variants: std.ArrayList(ast_mod.EnumVariant) = .empty;
        defer variants.deinit(self.gpa);

        while (!self.isAt(.r_brace) and !self.isAt(.eof)) {
            const vsp = self.peek().span;
            const vname = (try self.parseName(true)) orelse break;
            var payload: std.ArrayList(ast_mod.TypeExprId) = .empty;
            defer payload.deinit(self.gpa);
            var named_fields: std.ArrayList(ast_mod.StructField) = .empty;
            defer named_fields.deinit(self.gpa);

            if (self.eat(.l_paren)) {
                while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
                    const sp = self.peek().span;
                    if (self.isAt(.ident) and self.peekAt(1).kind == .colon) {
                        const field = (try self.parseIdent()).?;
                        self.advance();
                        try named_fields.append(self.gpa, .{ .is_pub = true, .name = field, .ty = try self.parseTypeExpr(), .span = sp });
                    } else try payload.append(self.gpa, try self.parseTypeExpr());
                    if (!self.eat(.comma) or self.isAt(.r_paren)) break;
                }
                _ = try self.expect(.r_paren);
            }
            try variants.append(self.gpa, .{
                .name = vname,
                .payload_types = try self.ast.dupe(ast_mod.TypeExprId, payload.items),
                .named_fields = try self.ast.dupe(ast_mod.StructField, named_fields.items),
                .span = Span.merge(vsp, self.peek().span),
            });
            if (!self.eat(.pipe)) break;
        }

        return .{
            .is_pub = is_pub,
            .attrs = attrs,
            .name = name,
            .generic_params = generics,
            .variants = try self.ast.dupe(ast_mod.EnumVariant, variants.items),
            .span = Span.merge(start_span, self.peek().span),
        };
    }

    fn parseTraitDecl(self: *Parser, is_pub: bool, start_span: Span) ParseError!ast_mod.TraitDecl {
        _ = try self.expect(.kw_trait);
        const name = (try self.parseName(true)) orelse .empty;
        const generics = try self.parseGenericParams();
        _ = try self.expect(.l_brace);

        var assoc_types: std.ArrayList(ast_mod.AssocTypeDecl) = .empty;
        defer assoc_types.deinit(self.gpa);
        var methods: std.ArrayList(ast_mod.FnDecl) = .empty;
        defer methods.deinit(self.gpa);

        while (!self.isAt(.r_brace) and !self.isAt(.eof)) {
            if (self.eat(.semi)) continue;
            if (self.isAt(.kw_type)) {
                const asp = self.peek().span;
                self.advance();
                const aname = (try self.parseIdent()) orelse break;
                var blist: std.ArrayList(ast_mod.TypeBound) = .empty;
                defer blist.deinit(self.gpa);
                if (self.eat(.colon)) {
                    while (true) {
                        try blist.append(self.gpa, try self.parseTypeBound());
                        if (!self.eat(.plus)) break;
                    }
                }
                var def_ty: ?ast_mod.TypeExprId = null;
                if (self.eat(.eq)) def_ty = try self.parseTypeExpr();
                if (!self.isAt(.r_brace)) _ = try self.expect(.semi);
                try assoc_types.append(self.gpa, .{
                    .name = aname,
                    .bounds = try self.ast.dupe(ast_mod.TypeBound, blist.items),
                    .default_ty = def_ty,
                    .span = Span.merge(asp, self.peek().span),
                });
            } else {
                const msp = self.peek().span;
                const mattrs = try self.parseAttributes();
                const before = self.pos;
                const m = try self.parseFnDecl(false, mattrs, msp, true);
                if (self.pos == before) self.advance();
                try methods.append(self.gpa, m);
            }
        }
        _ = try self.expect(.r_brace);
        return .{
            .is_pub = is_pub,
            .name = name,
            .generic_params = generics,
            .assoc_types = try self.ast.dupe(ast_mod.AssocTypeDecl, assoc_types.items),
            .methods = try self.ast.dupe(ast_mod.FnDecl, methods.items),
            .span = Span.merge(start_span, self.peek().span),
        };
    }

    fn parseImplDecl(self: *Parser, start_span: Span) ParseError!ast_mod.ImplDecl {
        _ = try self.expect(.kw_instance);
        const generics = try self.parseGenericParams();
        const first_ty = try self.parseTypeExpr();
        const trait_ref = first_ty;
        var target_type = first_ty;
        switch (self.ast.types.items[first_ty.index()].kind) {
            .named => |ref| if (ref.args.len != 0) {
                target_type = ref.args[0];
            } else {
                try self.diags.addError(self.gpa, .syntax_error, start_span, "instance requires a type argument", .{});
            },
            else => try self.diags.addError(self.gpa, .syntax_error, start_span, "expected trait name", .{}),
        }
        const constrained = try self.parseWhere(generics);
        _ = try self.expect(.l_brace);

        var assoc_types: std.ArrayList(ast_mod.AssocTypeBinding) = .empty;
        defer assoc_types.deinit(self.gpa);
        var methods: std.ArrayList(ast_mod.FnDecl) = .empty;
        defer methods.deinit(self.gpa);

        while (!self.isAt(.r_brace) and !self.isAt(.eof)) {
            if (self.eat(.semi)) continue;
            if (self.isAt(.kw_type)) {
                const asp = self.peek().span;
                self.advance();
                const aname = (try self.parseIdent()) orelse break;
                _ = try self.expect(.eq);
                const aty = try self.parseTypeExpr();
                if (!self.isAt(.r_brace)) _ = try self.expect(.semi);
                try assoc_types.append(self.gpa, .{ .name = aname, .ty = aty, .span = asp });
            } else {
                const msp = self.peek().span;
                const mattrs = try self.parseAttributes();
                const before = self.pos;
                const m = try self.parseFnDecl(false, mattrs, msp, false);
                if (self.pos == before) self.advance();
                try methods.append(self.gpa, m);
            }
        }
        _ = try self.expect(.r_brace);
        return .{
            .generic_params = constrained,
            .trait_ref = trait_ref,
            .target_type = target_type,
            .assoc_types = try self.ast.dupe(ast_mod.AssocTypeBinding, assoc_types.items),
            .methods = try self.ast.dupe(ast_mod.FnDecl, methods.items),
            .span = Span.merge(start_span, self.peek().span),
        };
    }

    fn parseStaticDecl(self: *Parser, is_pub: bool, start_span: Span) ParseError!ast_mod.StaticDecl {
        _ = try self.expect(.kw_static);
        if (self.eat(.kw_mut)) {
            try self.diags.addError(self.gpa, .syntax_error, start_span, "`static mut` is not supported in v0.1.0; use immutable `static` with `IrqLock<T>` or `Mutex<T>`", .{});
        }
        const name = (try self.parseName(true)) orelse .empty;
        _ = try self.expect(.colon);
        const ty = try self.parseTypeExpr();
        _ = try self.expect(.eq);
        const init_expr = try self.parseExpr();
        return .{
            .is_pub = is_pub,
            .name = name,
            .ty = ty,
            .init = init_expr,
            .span = Span.merge(start_span, self.peek().span),
        };
    }

    fn parseTypeAliasDecl(self: *Parser, is_pub: bool, start_span: Span) ParseError!ast_mod.TypeAliasDecl {
        _ = try self.expect(.kw_alias);
        const name = (try self.parseName(true)) orelse .empty;
        const generics = try self.parseGenericParams();
        _ = try self.expect(.eq);
        const target = try self.parseTypeExpr();
        return .{
            .is_pub = is_pub,
            .name = name,
            .generic_params = generics,
            .target = target,
            .span = Span.merge(start_span, self.peek().span),
        };
    }

    fn parseTypePath(self: *Parser) ParseError![]const SymbolId {
        var parts: std.ArrayList(SymbolId) = .empty;
        defer parts.deinit(self.gpa);
        while (true) {
            const name = (try self.parseIdent()) orelse break;
            try parts.append(self.gpa, name);
            if (!self.eat(.dot)) break;
        }
        return try self.ast.dupe(SymbolId, parts.items);
    }

    fn parseTypeExpr(self: *Parser) ParseError!ast_mod.TypeExprId {
        const start = self.peek().span;
        const access = self.peek().kind;
        const qualified = self.eat(.kw_mut) or self.eat(.kw_once);
        const input = try self.parseViewType();
        if (!qualified and !self.isAt(.arrow)) return input;
        _ = try self.expect(.arrow);
        const bound = try self.callableBound(input, try self.parseTypeExpr(), access, start);
        return try self.ast.addType(self.gpa, .{
            .span = Span.merge(start, self.peek().span),
            .kind = .{ .impl_trait = .{
                .bounds = try self.ast.dupe(ast_mod.TypeBound, &.{bound}),
            } },
        });
    }

    fn callableBound(self: *Parser, input: ast_mod.TypeExprId, ret: ast_mod.TypeExprId, access: TokenKind, span: Span) ParseError!ast_mod.TypeBound {
        const name = try self.interner.intern(self.gpa, switch (access) {
            .kw_mut => "FnMut",
            .kw_once => "FnOnce",
            else => "Fn",
        });
        return .{ .span = span, .path = try self.ast.dupe(SymbolId, &.{name}), .fn_ret = ret, .fn_params = switch (self.ast.types.items[input.index()].kind) {
            .unit => &.{},
            .tuple => |elems| elems,
            else => try self.ast.dupe(ast_mod.TypeExprId, &.{input}),
        } };
    }

    fn parseViewType(self: *Parser) ParseError!ast_mod.TypeExprId {
        const start = self.peek().span;
        if (self.eat(.amp)) {
            const rkind: ast_mod.RefKind =
                if (self.eat(.kw_mut)) .exclusive else if (self.eat(.kw_out)) .out else .shared;
            const inner = try self.parseViewType();
            return try self.ast.addType(self.gpa, .{
                .span = Span.merge(start, self.peek().span),
                .kind = .{ .ref_ty = .{ .kind = rkind, .inner = inner } },
            });
        }

        if (self.eat(.star)) {
            const is_mut = self.eat(.kw_mut);
            const inner = try self.parseViewType();
            return try self.ast.addType(self.gpa, .{
                .span = Span.merge(start, self.peek().span),
                .kind = .{ .raw_ptr = .{ .is_mut = is_mut, .inner = inner } },
            });
        }

        if (self.eat(.l_bracket)) {
            const elem = try self.parseTypeExpr();
            if (self.eat(.semi)) {
                const len_expr = try self.parseExpr();
                _ = try self.expect(.r_bracket);
                return try self.ast.addType(self.gpa, .{
                    .span = Span.merge(start, self.peek().span),
                    .kind = .{ .array = .{ .elem = elem, .len = len_expr } },
                });
            }
            _ = try self.expect(.r_bracket);
            return try self.ast.addType(self.gpa, .{
                .span = Span.merge(start, self.peek().span),
                .kind = .{ .slice = elem },
            });
        }

        if (self.eat(.l_paren)) {
            if (self.eat(.r_paren)) {
                return try self.ast.addType(self.gpa, .{ .span = Span.merge(start, self.peek().span), .kind = .unit });
            }
            var elems: std.ArrayList(ast_mod.TypeExprId) = .empty;
            defer elems.deinit(self.gpa);
            while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
                try elems.append(self.gpa, try self.parseTypeExpr());
                if (!self.eat(.comma)) break;
            }
            _ = try self.expect(.r_paren);
            return try self.ast.addType(self.gpa, .{
                .span = Span.merge(start, self.peek().span),
                .kind = .{ .tuple = try self.ast.dupe(ast_mod.TypeExprId, elems.items) },
            });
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
                try bounds.append(self.gpa, try self.parseTypeBound());
                _ = try self.expect(.plus);
                while (true) {
                    try bounds.append(self.gpa, try self.parseTypeBound());
                    if (!self.eat(.plus)) break;
                }
                _ = try self.expect(.r_paren);
            }
            if (bounds.items.len == 0) {
                if (!dynamic and (self.isAt(.kw_mut) or self.isAt(.kw_once))) {
                    try self.diags.addError(self.gpa, .syntax_error, self.peek().span, "code pointer `fn (...)` cannot be `mut` or `once`", .{});
                }
                const sig = try self.parseTypeExpr();
                from_clause = try self.parseOriginClause();
                _ = try self.expect(.r_paren);
                switch (self.ast.types.items[sig.index()].kind) {
                    .impl_trait => |it| {
                        const bound = it.bounds[0];
                        if (!dynamic) return try self.ast.addType(self.gpa, .{
                            .span = Span.merge(start, self.peek().span),
                            .kind = .{ .fn_ptr = .{
                                .params = bound.fn_params.?,
                                .ret = bound.fn_ret,
                                .from_clause = from_clause,
                            } },
                        });
                        try bounds.append(self.gpa, bound);
                    },
                    else => try self.diags.addError(self.gpa, .syntax_error, start, "expected callable signature", .{}),
                }
            }
            const items = try self.ast.dupe(ast_mod.TypeBound, bounds.items);
            return try self.ast.addType(self.gpa, .{
                .span = Span.merge(start, self.peek().span),
                .kind = if (dynamic) .{ .dyn_trait = .{ .bounds = items, .from_clause = from_clause } } else .{ .erased_fn = items },
            });
        }

        const path = try self.parseTypePath();
        const args = if (self.isAt(.lt)) try self.parseTypeArgs() else &[_]ast_mod.TypeExprId{};
        return try self.ast.addType(self.gpa, .{
            .span = Span.merge(start, self.peek().span),
            .kind = .{ .named = .{ .path = path, .args = args } },
        });
    }

    fn parseTypeArgs(self: *Parser) ParseError![]const ast_mod.TypeExprId {
        _ = try self.expect(.lt);
        var args: std.ArrayList(ast_mod.TypeExprId) = .empty;
        defer args.deinit(self.gpa);
        while (!self.isAtGt() and !self.isAt(.eof)) {
            const token = self.peek();
            const ty = if (self.eat(.int_lit)) try self.ast.addType(self.gpa, .{ .span = token.span, .kind = .{ .int_arg = try self.integer(token) } }) else try self.parseTypeExpr();
            try args.append(self.gpa, ty);
            if (!self.eat(.comma)) break;
        }
        _ = try self.expectGt();
        return try self.ast.dupe(ast_mod.TypeExprId, args.items);
    }

    fn afterGroup(self: *const Parser, offset: usize, open: TokenKind, close: TokenKind) ?usize {
        var depth: usize = 0;
        var i = offset;
        while (true) : (i += 1) {
            const token = self.peekAt(i);
            if (token.kind == .eof) return null;
            if (token.kind == open) depth += 1;
            if (token.kind == close) {
                depth -= 1;
                if (depth == 0) return i + 1;
            }
        }
    }

    fn startsBinding(self: *const Parser) bool {
        switch (self.peek().kind) {
            .ident, .kw_mut, .amp, .l_paren, .int_lit, .float_lit, .kw_true, .kw_false, .char_lit, .string_lit => {},
            else => return false,
        }
        var depth: usize = 0;
        var i: usize = 0;
        while (true) : (i += 1) {
            const token = self.peekAt(i);
            switch (token.kind) {
                .l_paren, .l_bracket => depth += 1,
                .r_paren, .r_bracket => if (depth == 0) return false else {
                    depth -= 1;
                },
                .eq => return depth == 0,
                .eof, .l_brace, .r_brace, .store => return false,
                .semi => if (depth == 0) return false,
                else => {},
            }
        }
    }

    fn startsStore(self: *const Parser) bool {
        var depth: usize = 0;
        var i: usize = 0;
        while (true) : (i += 1) {
            const token = self.peekAt(i);
            switch (token.kind) {
                .l_paren, .l_bracket => depth += 1,
                .r_paren, .r_bracket => if (depth == 0) return false else {
                    depth -= 1;
                },
                .store, .plus_eq, .minus_eq, .star_eq, .slash_eq, .percent_eq => return depth == 0,
                .eof, .l_brace, .r_brace, .eq => return false,
                .semi => if (depth == 0) return false,
                else => {},
            }
        }
    }

    fn isTupleOrUnitParen(self: *const Parser) bool {
        if (!self.isAt(.l_paren)) return false;
        if (self.peekAt(1).kind == .r_paren) return true;
        var depth: usize = 0;
        var i: usize = 1;
        while (true) : (i += 1) {
            const t = self.peekAt(i);
            switch (t.kind) {
                .eof => return false,
                .l_paren, .l_bracket, .l_brace => depth += 1,
                .r_paren => {
                    if (depth == 0) return false;
                    depth -= 1;
                },
                .r_bracket, .r_brace => {
                    if (depth == 0) return false;
                    depth -= 1;
                },
                .comma => if (depth == 0) return true,
                else => {},
            }
        }
    }

    fn hasWhitespaceAfter(self: *const Parser, t: Token) bool {
        if (t.span.end >= self.source.len) return false;
        const c = self.source[t.span.end];
        return c == ' ' or c == '\t' or c == '\r' or c == '\n';
    }

    fn hasTopLevelPlusInParens(self: *const Parser) bool {
        var paren_depth: usize = 0;
        var angle_depth: usize = 0;
        var bracket_depth: usize = 0;
        var i: usize = 0;
        while (true) : (i += 1) {
            const t = self.peekAt(i);
            switch (t.kind) {
                .eof => return false,
                .l_paren => paren_depth += 1,
                .r_paren => {
                    if (paren_depth == 0) return false;
                    paren_depth -= 1;
                },
                .l_bracket => bracket_depth += 1,
                .r_bracket => if (bracket_depth > 0) {
                    bracket_depth -= 1;
                },
                .lt => angle_depth += 1,
                .gt => if (angle_depth > 0) {
                    angle_depth -= 1;
                },
                .shr => {
                    if (angle_depth >= 2) angle_depth -= 2 else angle_depth = 0;
                },
                .plus => if (paren_depth == 0 and angle_depth == 0 and bracket_depth == 0) return true,
                else => {},
            }
        }
    }

    fn afterAngleGroup(self: *const Parser, offset: usize) ?usize {
        if (self.peekAt(offset).kind != .lt) return null;
        var depth: usize = 0;
        var i = offset;
        while (true) : (i += 1) {
            const t = self.peekAt(i);
            switch (t.kind) {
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
            }
        }
    }

    fn isCommaBracket(self: *const Parser) bool {
        if (!self.isAt(.l_bracket)) return false;
        if (self.peekAt(1).kind == .r_bracket) return true;
        var depth: usize = 0;
        var i: usize = 1;
        while (true) : (i += 1) {
            const t = self.peekAt(i);
            switch (t.kind) {
                .eof => return false,
                .l_paren, .l_bracket, .l_brace => depth += 1,
                .r_bracket => {
                    if (depth == 0) return false;
                    depth -= 1;
                },
                .r_paren, .r_brace => {
                    if (depth == 0) return false;
                    depth -= 1;
                },
                .comma => if (depth == 0) return true,
                else => {},
            }
        }
    }

    fn checkStrictAsi(self: *Parser, prev_was_jump_no_val: bool, prev_was_expr_stmt: bool) ParseError!void {
        const next = self.peek();
        if (next.kind == .r_brace or next.kind == .eof) return;
        if (prev_was_jump_no_val) {
            try self.diags.addError(self.gpa, .syntax_error, next.span, "ambiguous newline after `return`/`break`; put the value on the same line or terminate with `;`", .{});
            return;
        }
        if (self.startsBinding() or self.startsLambda() or self.startsStore()) return;
        switch (next.kind) {
            .minus, .star, .amp => {
                if (self.hasWhitespaceAfter(next)) {
                    try self.diags.addError(self.gpa, .syntax_error, next.span, "ambiguous newline before `{s}`; put binary operators at the end of the previous line or terminate with `;`", .{self.tokenText(next)});
                }
            },
            .l_paren => {
                if (!self.isTupleOrUnitParen()) {
                    try self.diags.addError(self.gpa, .syntax_error, next.span, "ambiguous newline before `(`; keep call arguments on the same line or terminate the previous statement with `;`", .{});
                }
            },
            .l_bracket => {
                if (prev_was_expr_stmt and !self.isCommaBracket()) {
                    try self.diags.addError(self.gpa, .syntax_error, next.span, "ambiguous newline before `[`; keep indexing on the same line or terminate the previous statement with `;`", .{});
                }
            },
            else => {},
        }
    }

    fn parseBlockExpr(self: *Parser) ParseError!ast_mod.ExprId {
        const start = self.peek().span;
        _ = try self.expect(.l_brace);
        var stmts: std.ArrayList(ast_mod.StmtId) = .empty;
        defer stmts.deinit(self.gpa);
        var tail: ?ast_mod.ExprId = null;
        var prev_was_return = false;
        var prev_was_expr_stmt = false;

        while (!self.isAt(.r_brace) and !self.isAt(.eof)) {
            if (stmts.items.len != 0) {
                const semi_tok = self.peek();
                const ok = try self.expect(.semi);
                if (ok and semi_tok.implicit) {
                    try self.checkStrictAsi(prev_was_return, prev_was_expr_stmt);
                }
            }
            while (self.eat(.semi)) {}
            if (self.isAt(.r_brace) or self.isAt(.eof)) break;
            prev_was_return = false;
            prev_was_expr_stmt = false;
            const ssp = self.peek().span;

            // Local function declarations always start cleanly with `fn`
            if (self.isAt(.kw_fn)) {
                if (try self.parseItem()) |item_id| {
                    try stmts.append(self.gpa, try self.ast.addStmt(self.gpa, .{
                        .span = Span.merge(ssp, self.peek().span),
                        .kind = .{ .item_stmt = item_id },
                    }));
                    continue;
                }
            }

            if (self.startsBinding()) {
                const pat = try self.parsePattern();
                const ty = if (self.eat(.colon)) try self.parseTypeExpr() else null;
                _ = try self.expect(.eq);
                const init_e = try self.parseExpr();
                try stmts.append(self.gpa, try self.ast.addStmt(self.gpa, .{
                    .span = Span.merge(ssp, self.peek().span),
                    .kind = .{ .let_stmt = .{ .pattern = pat, .ty = ty, .init = init_e } },
                }));
                continue;
            }
            var expr = try self.parseExpr();
            if (binPrecedence(self.peek().kind)) |info| {
                if (info.prec == 1) {
                    self.advance();
                    const rhs = try self.parseExpr();
                    expr = try self.ast.addExpr(self.gpa, .{ .span = Span.merge(ssp, self.peek().span), .kind = .{ .binary = .{ .op = info.op, .lhs = expr, .rhs = rhs } } });
                }
            }
            const has_semi = self.isAt(.semi);
            if (!has_semi and self.isAt(.r_brace)) {
                tail = expr;
                break;
            }
            const ek = self.ast.exprs.items[expr.index()].kind;
            prev_was_return = (ek == .return_expr and ek.return_expr == null) or (ek == .break_expr and ek.break_expr == null);
            prev_was_expr_stmt = self.ast.exprs.items[expr.index()].kind != .binary or switch (self.ast.exprs.items[expr.index()].kind.binary.op) {
                .assign, .add_assign, .sub_assign, .mul_assign, .div_assign, .rem_assign => false,
                else => true,
            };
            try stmts.append(self.gpa, try self.ast.addStmt(self.gpa, .{
                .span = Span.merge(ssp, self.peek().span),
                .kind = .{ .expr_stmt = .{ .expr = expr, .has_semi = has_semi } },
            }));
        }
        _ = try self.expect(.r_brace);
        return try self.ast.addExpr(self.gpa, .{
            .span = Span.merge(start, self.peek().span),
            .kind = .{ .block = .{
                .stmts = try self.ast.dupe(ast_mod.StmtId, stmts.items),
                .tail = tail,
            } },
        });
    }

    fn parseExpr(self: *Parser) ParseError!ast_mod.ExprId {
        if (self.startsLambda()) {
            const start = self.peek().span;
            const move = self.eat(.kw_move);
            const wrapped = self.eat(.l_paren);
            var params: std.ArrayList(ast_mod.ClosureParam) = .empty;
            defer params.deinit(self.gpa);
            while (!self.isAt(.r_paren)) {
                const sp = self.peek().span;
                const pat = try self.parsePattern();
                const kind = self.ast.patterns.items[pat.index()].kind;
                const name = if (kind == .ident) kind.ident.name else SymbolId.empty;
                const ty = if (self.eat(.colon)) try self.parseTypeExpr() else null;
                try params.append(self.gpa, .{ .span = sp, .name = name, .ty = ty });
                if (!wrapped or !self.eat(.comma)) break;
            }
            if (wrapped) _ = try self.expect(.r_paren);
            _ = try self.expect(.arrow);
            const body = try self.parseExpr();
            return try self.ast.addExpr(self.gpa, .{ .span = Span.merge(start, self.peek().span), .kind = .{ .closure = .{ .is_move = move, .params = try self.ast.dupe(ast_mod.ClosureParam, params.items), .ret_type = null, .body = body } } });
        }
        return try self.parseBinary(2);
    }

    fn startsLambda(self: *const Parser) bool {
        const offset: usize = @intFromBool(self.isAt(.kw_move));
        if (self.peekAt(offset).kind == .ident) return self.peekAt(offset + 1).kind == .arrow;
        if (self.peekAt(offset).kind != .l_paren) return false;
        const end = self.afterGroup(offset, .l_paren, .r_paren) orelse return false;
        return self.peekAt(end).kind == .arrow;
    }

    fn binPrecedence(kind: TokenKind) ?struct { prec: u8, op: ast_mod.BinaryOp, right_assoc: bool } {
        return switch (kind) {
            .store => .{ .prec = 1, .op = .assign, .right_assoc = true },
            .plus_eq => .{ .prec = 1, .op = .add_assign, .right_assoc = true },
            .minus_eq => .{ .prec = 1, .op = .sub_assign, .right_assoc = true },
            .star_eq => .{ .prec = 1, .op = .mul_assign, .right_assoc = true },
            .percent_eq => .{ .prec = 1, .op = .rem_assign, .right_assoc = true },
            .slash_eq => .{ .prec = 1, .op = .div_assign, .right_assoc = true },
            .kw_or => .{ .prec = 2, .op = .log_or, .right_assoc = false },
            .kw_and => .{ .prec = 3, .op = .log_and, .right_assoc = false },
            .eq_eq => .{ .prec = 4, .op = .eq, .right_assoc = false },
            .bang_eq => .{ .prec = 4, .op = .ne, .right_assoc = false },
            .lt => .{ .prec = 4, .op = .lt, .right_assoc = false },
            .lt_eq => .{ .prec = 4, .op = .le, .right_assoc = false },
            .gt => .{ .prec = 4, .op = .gt, .right_assoc = false },
            .gt_eq => .{ .prec = 4, .op = .ge, .right_assoc = false },
            .pipe => .{ .prec = 6, .op = .bit_or, .right_assoc = false },
            .caret => .{ .prec = 6, .op = .bit_xor, .right_assoc = false },
            .amp => .{ .prec = 6, .op = .bit_and, .right_assoc = false },
            .shl => .{ .prec = 8, .op = .shl, .right_assoc = false },
            .shr => .{ .prec = 8, .op = .shr, .right_assoc = false },
            .plus => .{ .prec = 9, .op = .add, .right_assoc = false },
            .plus_percent => .{ .prec = 9, .op = .add_wrap, .right_assoc = false },
            .plus_pipe => .{ .prec = 9, .op = .add_sat, .right_assoc = false },
            .minus => .{ .prec = 9, .op = .sub, .right_assoc = false },
            .minus_percent => .{ .prec = 9, .op = .sub_wrap, .right_assoc = false },
            .minus_pipe => .{ .prec = 9, .op = .sub_sat, .right_assoc = false },
            .star => .{ .prec = 10, .op = .mul, .right_assoc = false },
            .star_percent => .{ .prec = 10, .op = .mul_wrap, .right_assoc = false },
            .slash => .{ .prec = 10, .op = .div, .right_assoc = false },
            .percent => .{ .prec = 10, .op = .rem, .right_assoc = false },
            else => null,
        };
    }

    fn parseBinary(self: *Parser, min_prec: u8) ParseError!ast_mod.ExprId {
        var lhs = try self.parseUnary();
        var prev_bit_op: ?ast_mod.BinaryOp = null;
        while (true) {
            if (min_prec <= 5 and self.eat(.dot_dot)) {
                const rhs = try self.parseBinary(6);
                lhs = try self.ast.addExpr(self.gpa, .{ .span = Span.merge(self.ast.exprs.items[lhs.index()].span, self.peek().span), .kind = .{ .range_expr = .{ .start = lhs, .end = rhs } } });
                if (self.isAt(.dot_dot)) try self.diags.addError(self.gpa, .syntax_error, self.peek().span, "range operators cannot be chained", .{});
                prev_bit_op = null;
                continue;
            }
            const info = binPrecedence(self.peek().kind) orelse break;
            if (info.prec < min_prec) break;
            const op_span = self.peek().span;
            if (info.prec == 6) {
                if (prev_bit_op) |prev| {
                    if (prev != info.op) {
                        try self.diags.addError(self.gpa, .syntax_error, op_span, "mixed bitwise operators require parentheses", .{});
                    }
                }
                prev_bit_op = info.op;
            } else {
                prev_bit_op = null;
            }
            self.advance();
            const next_min = if (info.right_assoc) info.prec else info.prec + 1;
            const rhs = try self.parseBinary(next_min);
            if (info.prec == 4) {
                if (binPrecedence(self.peek().kind)) |next| {
                    if (next.prec == 4) try self.diags.addError(self.gpa, .syntax_error, self.peek().span, "comparisons cannot be chained", .{});
                }
            }
            const sp = Span.merge(self.ast.exprs.items[lhs.index()].span, self.ast.exprs.items[rhs.index()].span);
            lhs = try self.ast.addExpr(self.gpa, .{
                .span = sp,
                .kind = .{ .binary = .{ .op = info.op, .lhs = lhs, .rhs = rhs } },
            });
        }
        return lhs;
    }

    fn parseUnary(self: *Parser) ParseError!ast_mod.ExprId {
        const start = self.peek().span;
        if (self.eat(.minus)) {
            const inner = try self.parseUnary();
            return try self.ast.addExpr(self.gpa, .{
                .span = Span.merge(start, self.peek().span),
                .kind = .{ .unary = .{ .op = .neg, .operand = inner } },
            });
        }
        if (self.eat(.kw_not)) {
            const inner = try self.parseBinary(4);
            return try self.ast.addExpr(self.gpa, .{ .span = Span.merge(start, self.peek().span), .kind = .{ .unary = .{ .op = .not, .operand = inner } } });
        }
        if (self.eat(.star)) {
            const inner = try self.parseUnary();
            return try self.ast.addExpr(self.gpa, .{
                .span = Span.merge(start, self.peek().span),
                .kind = .{ .unary = .{ .op = .deref, .operand = inner } },
            });
        }
        if (self.eat(.amp)) {
            const op: ast_mod.UnaryOp = if (self.eat(.kw_mut)) .ref_mut else if (self.eat(.kw_out)) .ref_out else .ref_shared;
            const inner = try self.parseUnary();
            return try self.ast.addExpr(self.gpa, .{
                .span = Span.merge(start, self.peek().span),
                .kind = .{ .unary = .{ .op = op, .operand = inner } },
            });
        }
        return try self.parsePostfix();
    }

    fn parsePostfix(self: *Parser) ParseError!ast_mod.ExprId {
        var expr = try self.parsePrimary();
        while (true) {
            if (self.eat(.question)) {
                expr = try self.ast.addExpr(self.gpa, .{
                    .span = Span.merge(self.ast.exprs.items[expr.index()].span, self.peek().span),
                    .kind = .{ .try_op = expr },
                });
            } else if (self.eat(.dot)) {
                const name = (try self.parseIdent()) orelse break;
                const type_args = if (self.eat(.colon_colon)) try self.parseTypeArgs() else &[_]ast_mod.TypeExprId{};
                if (self.eat(.l_paren)) {
                    const args = try self.parseArgList(.r_paren);
                    expr = try self.ast.addExpr(self.gpa, .{
                        .span = Span.merge(self.ast.exprs.items[expr.index()].span, self.peek().span),
                        .kind = .{ .method_call = .{ .receiver = expr, .method = name, .type_args = type_args, .args = args } },
                    });
                } else {
                    if (type_args.len > 0) {
                        try self.diags.addError(self.gpa, .syntax_error, self.peek().span, "expected `(` after method type arguments", .{});
                    }
                    expr = try self.ast.addExpr(self.gpa, .{
                        .span = Span.merge(self.ast.exprs.items[expr.index()].span, self.peek().span),
                        .kind = .{ .field = .{ .base = expr, .name = name } },
                    });
                }
            } else if (self.eat(.colon_colon)) {
                const type_args = try self.parseTypeArgs();
                _ = try self.expect(.l_paren);
                const args = try self.parseArgList(.r_paren);
                expr = try self.ast.addExpr(self.gpa, .{
                    .span = Span.merge(self.ast.exprs.items[expr.index()].span, self.peek().span),
                    .kind = .{ .call = .{ .callee = expr, .type_args = type_args, .args = args } },
                });
            } else if (self.eat(.l_paren)) {
                const args = try self.parseArgList(.r_paren);
                expr = try self.ast.addExpr(self.gpa, .{
                    .span = Span.merge(self.ast.exprs.items[expr.index()].span, self.peek().span),
                    .kind = .{ .call = .{ .callee = expr, .args = args } },
                });
            } else if (self.eat(.l_bracket)) {
                const args = try self.parseArgList(.r_bracket);
                if (args.len == 0) try self.diags.addError(self.gpa, .syntax_error, self.peek().span, "expected index", .{});
                expr = try self.ast.addExpr(self.gpa, .{
                    .span = Span.merge(self.ast.exprs.items[expr.index()].span, self.peek().span),
                    .kind = if (args.len == 1) .{ .index = .{ .base = expr, .idx = args[0] } } else .{ .multi_index = .{ .base = expr, .args = args } },
                });
            } else break;
        }
        return expr;
    }

    fn integer(self: *Parser, token: Token) ParseError!u64 {
        const raw = self.tokenText(token);
        const radix: u8 = if (std.ascii.startsWithIgnoreCase(raw, "0x")) 16 else if (std.ascii.startsWithIgnoreCase(raw, "0b")) 2 else 10;
        return std.fmt.parseInt(u64, if (radix == 10) raw else raw[2..], radix) catch {
            try self.diags.addError(self.gpa, .syntax_error, token.span, "invalid or oversized integer literal", .{});
            return 0;
        };
    }

    fn parseArg(self: *Parser) ParseError!ast_mod.ExprId {
        const label = if (self.isAt(.ident) and self.peekAt(1).kind == .colon) blk: {
            const name = try self.parseIdent();
            self.advance();
            break :blk name;
        } else null;
        const value = try self.parseExpr();
        self.ast.exprs.items[value.index()].argument_label = label;
        return value;
    }

    fn parseArgList(self: *Parser, close: TokenKind) ParseError![]const ast_mod.ExprId {
        var args: std.ArrayList(ast_mod.ExprId) = .empty;
        defer args.deinit(self.gpa);
        while (!self.isAt(close) and !self.isAt(.eof)) {
            try args.append(self.gpa, try self.parseArg());
            if (!self.eat(.comma)) break;
        }
        _ = try self.expect(close);
        return try self.ast.dupe(ast_mod.ExprId, args.items);
    }

    fn parsePrimary(self: *Parser) ParseError!ast_mod.ExprId {
        const t = self.peek();
        switch (t.kind) {
            .float_lit => {
                self.advance();
                const value = std.fmt.parseFloat(f64, self.tokenText(t)) catch {
                    try self.diags.addError(self.gpa, .syntax_error, t.span, "invalid floating point literal", .{});
                    return try self.ast.addExpr(self.gpa, .{ .span = t.span, .kind = .unit_lit });
                };
                return try self.ast.addExpr(self.gpa, .{ .span = t.span, .kind = .{ .float_lit = value } });
            },
            .int_lit => {
                self.advance();
                const val = try self.integer(t);
                return try self.ast.addExpr(self.gpa, .{ .span = t.span, .kind = .{ .int_lit = val } });
            },
            .kw_true => {
                self.advance();
                return try self.ast.addExpr(self.gpa, .{ .span = t.span, .kind = .{ .bool_lit = true } });
            },
            .kw_false => {
                self.advance();
                return try self.ast.addExpr(self.gpa, .{ .span = t.span, .kind = .{ .bool_lit = false } });
            },
            .string_lit => {
                self.advance();
                const sym = try self.internToken(t);
                return try self.ast.addExpr(self.gpa, .{ .span = t.span, .kind = .{ .string_lit = sym } });
            },
            .char_lit => {
                self.advance();
                const txt = self.tokenText(t);
                const c: u8 = if (txt.len >= 3) txt[1] else 0;
                return try self.ast.addExpr(self.gpa, .{ .span = t.span, .kind = .{ .char_lit = c } });
            },
            .l_brace => return try self.parseBlockExpr(),
            .kw_unsafe => {
                self.advance();
                const blk = try self.parseBlockExpr();
                return try self.ast.addExpr(self.gpa, .{
                    .span = Span.merge(t.span, self.peek().span),
                    .kind = .{ .unsafe_block = blk },
                });
            },
            .kw_if => {
                self.advance();
                const cond = try self.parseBinary(2);
                const then_b = try self.parseBlockExpr();
                var else_b: ?ast_mod.ExprId = null;
                if (self.eat(.kw_else)) {
                    else_b = if (self.isAt(.kw_if)) try self.parsePrimary() else try self.parseBlockExpr();
                }
                return try self.ast.addExpr(self.gpa, .{
                    .span = Span.merge(t.span, self.peek().span),
                    .kind = .{ .if_expr = .{ .cond = cond, .then_branch = then_b, .else_branch = else_b } },
                });
            },
            .kw_match => {
                self.advance();
                const scrutinee = try self.parseBinary(2);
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
                    try arms.append(self.gpa, .{
                        .pattern = pat,
                        .guard = guard,
                        .body = body,
                        .span = Span.merge(asp, self.peek().span),
                    });
                }
                _ = try self.expect(.r_brace);
                return try self.ast.addExpr(self.gpa, .{
                    .span = Span.merge(t.span, self.peek().span),
                    .kind = .{ .match_expr = .{
                        .scrutinee = scrutinee,
                        .arms = try self.ast.dupe(ast_mod.MatchArm, arms.items),
                    } },
                });
            },
            .kw_while => {
                self.advance();
                const cond = try self.parseBinary(2);
                const body = try self.parseBlockExpr();
                return try self.ast.addExpr(self.gpa, .{
                    .span = Span.merge(t.span, self.peek().span),
                    .kind = .{ .while_expr = .{ .cond = cond, .body = body } },
                });
            },
            .kw_loop => {
                self.advance();
                const body = try self.parseBlockExpr();
                return try self.ast.addExpr(self.gpa, .{
                    .span = Span.merge(t.span, self.peek().span),
                    .kind = .{ .loop_expr = body },
                });
            },
            .kw_for => {
                self.advance();
                const pat = try self.parsePattern();
                _ = try self.expect(.kw_in);
                const iter = try self.parseBinary(2);
                const body = try self.parseBlockExpr();
                return try self.ast.addExpr(self.gpa, .{
                    .span = Span.merge(t.span, self.peek().span),
                    .kind = .{ .for_expr = .{ .pattern = pat, .iter = iter, .body = body } },
                });
            },
            .kw_return => {
                self.advance();
                var val: ?ast_mod.ExprId = null;
                if (!self.isAt(.semi) and !self.isAt(.r_brace) and !self.isAt(.comma)) {
                    val = try self.parseExpr();
                }
                return try self.ast.addExpr(self.gpa, .{
                    .span = Span.merge(t.span, self.peek().span),
                    .kind = .{ .return_expr = val },
                });
            },
            .kw_break => {
                self.advance();
                var val: ?ast_mod.ExprId = null;
                if (!self.isAt(.semi) and !self.isAt(.r_brace) and !self.isAt(.comma)) {
                    val = try self.parseExpr();
                }
                return try self.ast.addExpr(self.gpa, .{
                    .span = Span.merge(t.span, self.peek().span),
                    .kind = .{ .break_expr = val },
                });
            },
            .kw_continue => {
                self.advance();
                return try self.ast.addExpr(self.gpa, .{ .span = t.span, .kind = .continue_expr });
            },
            .kw_become => {
                self.advance();
                const call = try self.parseExpr();
                return try self.ast.addExpr(self.gpa, .{
                    .span = Span.merge(t.span, self.peek().span),
                    .kind = .{ .become_expr = call },
                });
            },
            .l_paren => {
                self.advance();
                if (self.eat(.r_paren)) {
                    return try self.ast.addExpr(self.gpa, .{ .span = Span.merge(t.span, self.peek().span), .kind = .unit_lit });
                }
                const first = try self.parseExpr();
                if (self.eat(.comma)) {
                    var elems: std.ArrayList(ast_mod.ExprId) = .empty;
                    defer elems.deinit(self.gpa);
                    try elems.append(self.gpa, first);
                    while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
                        try elems.append(self.gpa, try self.parseExpr());
                        if (!self.eat(.comma)) break;
                    }
                    _ = try self.expect(.r_paren);
                    return try self.ast.addExpr(self.gpa, .{
                        .span = Span.merge(t.span, self.peek().span),
                        .kind = .{ .tuple_lit = try self.ast.dupe(ast_mod.ExprId, elems.items) },
                    });
                }
                _ = try self.expect(.r_paren);
                return first;
            },
            .l_bracket => {
                self.advance();
                var elems: std.ArrayList(ast_mod.ExprId) = .empty;
                defer elems.deinit(self.gpa);
                while (!self.isAt(.r_bracket) and !self.isAt(.eof)) {
                    try elems.append(self.gpa, try self.parseArg());
                    if (!self.eat(.comma)) break;
                }
                _ = try self.expect(.r_bracket);
                return try self.ast.addExpr(self.gpa, .{
                    .span = Span.merge(t.span, self.peek().span),
                    .kind = .{ .array_lit = try self.ast.dupe(ast_mod.ExprId, elems.items) },
                });
            },
            .ident => {
                const first_name = (try self.parseIdent()).?;
                var path_list: std.ArrayList(SymbolId) = .empty;
                defer path_list.deinit(self.gpa);
                try path_list.append(self.gpa, first_name);
                // Check for module-qualified uppercase constructor `mod.Point(x: 1)` without eating normal field access `a.b`
                while (self.isAt(.dot) and self.peekAt(1).kind == .ident) {
                    const next_tok = self.peekAt(1);
                    const is_upper_ctor = std.ascii.isUpper(self.tokenText(next_tok)[0]);
                    if (!is_upper_ctor) break;
                    self.advance(); // .
                    try path_list.append(self.gpa, (try self.parseIdent()).?);
                }
                const last_sym = path_list.items[path_list.items.len - 1];
                const last_text = self.interner.resolve(last_sym);
                const is_upper = last_text.len > 0 and std.ascii.isUpper(last_text[0]);
                const path = try self.ast.dupe(SymbolId, path_list.items);

                var type_args: []const ast_mod.TypeExprId = &.{};
                var is_named_ctor = false;
                if (is_upper and self.isAt(.colon_colon)) {
                    if (self.afterAngleGroup(1)) |after_gt| {
                        if (self.peekAt(after_gt).kind == .l_paren and self.peekAt(after_gt + 1).kind == .ident and self.peekAt(after_gt + 2).kind == .colon) {
                            self.advance(); // ::
                            type_args = try self.parseTypeArgs();
                            is_named_ctor = true;
                        }
                    }
                } else if (is_upper and self.isAt(.l_paren) and self.peekAt(1).kind == .ident and self.peekAt(2).kind == .colon) {
                    is_named_ctor = true;
                }

                if (is_named_ctor) {
                    self.advance();
                    var fields: std.ArrayList(ast_mod.StructFieldInit) = .empty;
                    defer fields.deinit(self.gpa);
                    while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
                        const fsp = self.peek().span;
                        const fname = (try self.parseIdent()) orelse break;
                        const fval = if (self.eat(.colon))
                            try self.parseExpr()
                        else blk: {
                            const seg = try self.ast.dupe(SymbolId, &.{fname});
                            break :blk try self.ast.addExpr(self.gpa, .{ .span = fsp, .kind = .{ .path = seg } });
                        };
                        try fields.append(self.gpa, .{ .name = fname, .value = fval, .span = fsp });
                        if (!self.eat(.comma)) break;
                    }
                    _ = try self.expect(.r_paren);
                    return try self.ast.addExpr(self.gpa, .{
                        .span = Span.merge(t.span, self.peek().span),
                        .kind = .{ .struct_lit = .{
                            .path = path,
                            .type_args = type_args,
                            .fields = try self.ast.dupe(ast_mod.StructFieldInit, fields.items),
                        } },
                    });
                }
                return try self.ast.addExpr(self.gpa, .{
                    .span = Span.merge(t.span, self.peek().span),
                    .kind = .{ .path = path },
                });
            },
            else => {
                try self.diags.addError(self.gpa, .syntax_error, t.span, "expected expression, found `{s}`", .{@tagName(t.kind)});
                self.advance();
                return try self.ast.addExpr(self.gpa, .{ .span = t.span, .kind = .unit_lit });
            },
        }
    }

    fn parsePattern(self: *Parser) ParseError!ast_mod.PatternId {
        const span = self.peek().span;
        const first = try self.parseSinglePattern();
        if (!self.isAt(.pipe)) return first;
        var alts: std.ArrayList(ast_mod.PatternId) = .empty;
        defer alts.deinit(self.gpa);
        try alts.append(self.gpa, first);
        while (self.eat(.pipe)) try alts.append(self.gpa, try self.parseSinglePattern());
        return try self.ast.addPattern(self.gpa, .{ .span = Span.merge(span, self.peek().span), .kind = .{ .alternatives = try self.ast.dupe(ast_mod.PatternId, alts.items) } });
    }

    fn parseSinglePattern(self: *Parser) ParseError!ast_mod.PatternId {
        const start = self.peek().span;
        if (self.eat(.amp)) {
            const exclusive = self.eat(.kw_mut);
            const name = (try self.parseIdent()) orelse .empty;
            return try self.ast.addPattern(self.gpa, .{ .span = Span.merge(start, self.peek().span), .kind = .{ .borrow = .{ .name = name, .exclusive = exclusive } } });
        }
        if (self.isAt(.char_lit) or self.isAt(.string_lit) or self.isAt(.float_lit)) {
            const value = try self.parsePrimary();
            return try self.ast.addPattern(self.gpa, .{ .span = start, .kind = .{ .literal = value } });
        }
        if (self.isAt(.ident) and std.mem.eql(u8, self.tokenText(self.peek()), "_")) {
            self.advance();
            return try self.ast.addPattern(self.gpa, .{ .span = start, .kind = .wildcard });
        }
        if (self.eat(.kw_mut)) {
            const name = (try self.parseIdent()) orelse .empty;
            return try self.ast.addPattern(self.gpa, .{
                .span = Span.merge(start, self.peek().span),
                .kind = .{ .ident = .{ .is_mut = true, .name = name } },
            });
        }
        if (self.isAt(.int_lit)) {
            const val = try self.integer(self.peek());
            self.advance();
            return try self.ast.addPattern(self.gpa, .{ .span = start, .kind = .{ .int_lit = val } });
        }
        if (self.eat(.kw_true)) {
            return try self.ast.addPattern(self.gpa, .{ .span = start, .kind = .{ .bool_lit = true } });
        }
        if (self.eat(.kw_false)) {
            return try self.ast.addPattern(self.gpa, .{ .span = start, .kind = .{ .bool_lit = false } });
        }
        if (self.eat(.l_paren)) {
            var elems: std.ArrayList(ast_mod.PatternId) = .empty;
            defer elems.deinit(self.gpa);
            while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
                try elems.append(self.gpa, try self.parsePattern());
                if (!self.eat(.comma)) break;
            }
            _ = try self.expect(.r_paren);
            return try self.ast.addPattern(self.gpa, .{
                .span = Span.merge(start, self.peek().span),
                .kind = .{ .tuple = try self.ast.dupe(ast_mod.PatternId, elems.items) },
            });
        }

        if (!self.isAt(.ident)) {
            try self.diags.addError(self.gpa, .syntax_error, self.peek().span, "expected pattern", .{});
            self.advance();
            return try self.ast.addPattern(self.gpa, .{ .span = start, .kind = .wildcard });
        }
        const path = try self.parseTypePath();
        const named = self.isAt(.l_paren) and (self.peekAt(2).kind == .colon or self.peekAt(1).kind == .dot_dot);
        if (!named and self.eat(.l_paren)) {
            var elems: std.ArrayList(ast_mod.PatternId) = .empty;
            defer elems.deinit(self.gpa);
            while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
                try elems.append(self.gpa, try self.parsePattern());
                if (!self.eat(.comma)) break;
            }
            _ = try self.expect(.r_paren);
            return try self.ast.addPattern(self.gpa, .{
                .span = Span.merge(start, self.peek().span),
                .kind = .{ .variant_tuple = .{
                    .path = path,
                    .elems = try self.ast.dupe(ast_mod.PatternId, elems.items),
                } },
            });
        }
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
            return try self.ast.addPattern(self.gpa, .{
                .span = Span.merge(start, self.peek().span),
                .kind = .{ .struct_pat = .{
                    .path = path,
                    .fields = try self.ast.dupe(ast_mod.PatternField, fields.items),
                    .has_rest = has_rest,
                } },
            });
        }
        if (path.len == 1) {
            const text = self.interner.resolve(path[0]);
            if (text.len > 0 and std.ascii.isUpper(text[0])) {
                return try self.ast.addPattern(self.gpa, .{ .span = start, .kind = .{ .path = path } });
            }
            return try self.ast.addPattern(self.gpa, .{
                .span = start,
                .kind = .{ .ident = .{ .is_mut = false, .name = path[0] } },
            });
        }
        return try self.ast.addPattern(self.gpa, .{ .span = start, .kind = .{ .path = path } });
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

    var interner = try Interner.init(gpa);
    defer interner.deinit(gpa);
    var diags: DiagnosticBag = .{};
    defer diags.deinit(gpa);

    var ast = try parseSource(gpa, .none, sample, &interner, &diags);
    defer ast.deinit(gpa);

    if (diags.hasErrors()) {
        const msg = try diags.formatAll(gpa, null);
        defer gpa.free(msg);
        std.debug.print("Parse errors:\n{s}\n", .{msg});
    }
    try std.testing.expect(!diags.hasErrors());
    try std.testing.expectEqual(@as(usize, 11), ast.top_level_items.items.len);
}

test "Parser rejects removed v0.2 features, mixed bitwise ops, and ambiguous ASI" {
    const gpa = std.testing.allocator;
    var interner = try Interner.init(gpa);
    defer interner.deinit(gpa);
    for ([_][]const u8{
        "old_no_fn() {}",
        "fn f() { let x = 1 }",
        "struct Old { x: u32 }",
        "fn f[t](x: Vec[t]) {}",
        "fn f() = true && false",
        "fn f() = 0 < 1 < 2",
        "extern fn f() {}",
        "static mut TICKS: u64 = 0",
        "late static CONFIG: u32",
        "fn f(a: u32, b: u32, c: u32) -> u32 = a | b & c",
        "fn f(a: u32, b: u32) -> u32 {\n x = a\n - b\n}",
        "fn f(a: u32) -> u32 {\n return\n a\n}",
        "fn f() {\n g()\n (1)\n}",
        "fn f() {\n arr\n [0]\n}",
    }) |source| {
        var diags: DiagnosticBag = .{};
        defer diags.deinit(gpa);
        var ast = try parseSource(gpa, .none, source, &interner, &diags);
        defer ast.deinit(gpa);
        if (!diags.hasErrors()) {
            std.debug.print("Expected syntax error for: {s}\n", .{source});
        }
        try std.testing.expect(diags.hasErrors());
    }
}

test "Parser accepts parenthesized bitwise ops, same-op chaining, and unambiguous unary lines" {
    const gpa = std.testing.allocator;
    var interner = try Interner.init(gpa);
    defer interner.deinit(gpa);
    const source =
        \\fn ok(a: u32, b: u32, c: u32) -> u32 {
        \\    x = a | b | c
        \\    y = a | (b & c)
        \\    r = &x
        \\    *r
        \\}
    ;
    var diags: DiagnosticBag = .{};
    defer diags.deinit(gpa);
    var ast = try parseSource(gpa, .none, source, &interner, &diags);
    defer ast.deinit(gpa);
    try std.testing.expect(!diags.hasErrors());
}
