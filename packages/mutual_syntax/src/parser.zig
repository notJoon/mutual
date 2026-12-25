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
        const before = p.pos;
        if (try p.parseItem()) |id| {
            try p.ast.top_level_items.append(gpa, id);
        } else if (p.pos == before) {
            // Recovery: skip offending token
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
    interner: *Interner,
    diags: *DiagnosticBag,
    ast: Ast,
    allow_struct_lit: bool = true,
    pending_gt: u8 = 0,

    fn peek(self: *const Parser) Token {
        if (self.pos >= self.tokens.len) return self.tokens[self.tokens.len - 1];
        return self.tokens[self.pos];
    }

    fn peekAt(self: *const Parser, offset: usize) Token {
        const idx = self.pos + offset;
        if (idx >= self.tokens.len) return self.tokens[self.tokens.len - 1];
        return self.tokens[idx];
    }

    fn isAt(self: *const Parser, kind: TokenKind) bool {
        return self.peek().kind == kind;
    }

    fn advance(self: *Parser) void {
        if (self.pos + 1 < self.tokens.len) self.pos += 1;
    }

    fn eat(self: *Parser, kind: TokenKind) bool {
        if (self.isAt(kind)) {
            self.advance();
            return true;
        }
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

    fn parseAttributes(self: *Parser) ParseError![]const ast_mod.Attribute {
        var list: std.ArrayList(ast_mod.Attribute) = .empty;
        defer list.deinit(self.gpa);

        while (self.isAt(.hash) and self.peekAt(1).kind == .l_bracket) {
            const start = self.peek().span;
            self.advance(); // #
            self.advance(); // [
            const name = (try self.parseIdent()) orelse break;
            var arg: ?SymbolId = null;
            if (self.eat(.l_paren)) {
                if (self.isAt(.ident)) {
                    arg = try self.internToken(self.peek());
                    self.advance();
                }
                _ = try self.expect(.r_paren);
            }
            const end = self.peek().span;
            _ = try self.expect(.r_bracket);
            try list.append(self.gpa, .{
                .name = name,
                .arg = arg,
                .span = Span.merge(start, end),
            });
        }
        return try self.ast.dupe(ast_mod.Attribute, list.items);
    }

    fn parseItem(self: *Parser) ParseError!?ast_mod.ItemId {
        const start_span = self.peek().span;
        const attrs = try self.parseAttributes();
        const is_pub = self.eat(.kw_pub);

        // Modifiers for struct/fn/static
        if (self.isAt(.kw_fn) or
            (self.isAt(.kw_unsafe) and self.peekAt(1).kind == .kw_fn) or
            (self.isAt(.kw_extern) and (self.peekAt(1).kind == .kw_fn or self.peekAt(1).kind == .string_lit)))
        {
            const decl = try self.parseFnDecl(is_pub, attrs, start_span);
            return try self.ast.addItem(self.gpa, .{ .span = decl.span, .kind = .{ .fn_decl = decl } });
        }

        if (self.isAt(.kw_struct) or self.isAt(.kw_view) or self.isAt(.kw_linear) or
            self.isAt(.kw_pinned) or self.isAt(.kw_packed) or
            (self.isAt(.kw_extern) and self.peekAt(1).kind == .kw_struct))
        {
            const decl = try self.parseStructDecl(is_pub, attrs, start_span);
            return try self.ast.addItem(self.gpa, .{ .span = decl.span, .kind = .{ .struct_decl = decl } });
        }

        if (self.isAt(.kw_enum)) {
            const decl = try self.parseEnumDecl(is_pub, attrs, start_span);
            return try self.ast.addItem(self.gpa, .{ .span = decl.span, .kind = .{ .enum_decl = decl } });
        }

        if (self.isAt(.kw_trait)) {
            const decl = try self.parseTraitDecl(is_pub, start_span);
            return try self.ast.addItem(self.gpa, .{ .span = decl.span, .kind = .{ .trait_decl = decl } });
        }

        if (self.isAt(.kw_impl)) {
            const decl = try self.parseImplDecl(start_span);
            return try self.ast.addItem(self.gpa, .{ .span = decl.span, .kind = .{ .impl_decl = decl } });
        }

        if (self.isAt(.kw_static) or self.isAt(.kw_late)) {
            const decl = try self.parseStaticDecl(is_pub, start_span);
            return try self.ast.addItem(self.gpa, .{ .span = decl.span, .kind = .{ .static_decl = decl } });
        }

        if (self.isAt(.kw_type)) {
            const decl = try self.parseTypeAliasDecl(is_pub, start_span);
            return try self.ast.addItem(self.gpa, .{ .span = decl.span, .kind = .{ .type_alias = decl } });
        }

        return null;
    }

    fn parseGenericParams(self: *Parser) ParseError![]const ast_mod.GenericParam {
        if (!self.eat(.lt)) return &.{};
        var params: std.ArrayList(ast_mod.GenericParam) = .empty;
        defer params.deinit(self.gpa);

        while (!self.isAt(.gt) and !self.isAt(.eof)) {
            const sp = self.peek().span;
            const is_const = self.eat(.kw_const);
            const name = (try self.parseIdent()) orelse break;
            var const_ty: ?ast_mod.TypeExprId = null;
            var bounds_list: std.ArrayList(ast_mod.TypeBound) = .empty;
            defer bounds_list.deinit(self.gpa);

            if (self.eat(.colon)) {
                if (is_const) {
                    const_ty = try self.parseTypeExpr();
                } else {
                    while (true) {
                        const b = try self.parseTypeBound();
                        try bounds_list.append(self.gpa, b);
                        if (!self.eat(.plus)) break;
                    }
                }
            }
            const end_sp = self.peek().span;
            try params.append(self.gpa, .{
                .name = name,
                .is_const = is_const,
                .const_ty = const_ty,
                .bounds = try self.ast.dupe(ast_mod.TypeBound, bounds_list.items),
                .span = Span.merge(sp, end_sp),
            });
            if (!self.eat(.comma)) break;
        }
        _ = try self.expect(.gt);
        return try self.ast.dupe(ast_mod.GenericParam, params.items);
    }

    fn parseTypeBound(self: *Parser) ParseError!ast_mod.TypeBound {
        const start = self.peek().span;
        const relaxed = self.eat(.question);
        const path = try self.parsePath();
        var args: []const ast_mod.TypeExprId = &.{};
        var fn_params: ?[]const ast_mod.TypeExprId = null;
        var fn_ret: ?ast_mod.TypeExprId = null;

        if (self.isAt(.l_paren)) {
            self.advance();
            var plist: std.ArrayList(ast_mod.TypeExprId) = .empty;
            defer plist.deinit(self.gpa);
            while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
                try plist.append(self.gpa, try self.parseTypeExpr());
                if (!self.eat(.comma)) break;
            }
            _ = try self.expect(.r_paren);
            fn_params = try self.ast.dupe(ast_mod.TypeExprId, plist.items);
            if (self.eat(.arrow)) {
                fn_ret = try self.parseTypeExpr();
            }
        } else if (self.isAt(.lt)) {
            args = try self.parseTypeArgsSafe();
        }
        return .{
            .relaxed = relaxed,
            .path = path,
            .args = args,
            .fn_params = fn_params,
            .fn_ret = fn_ret,
            .span = Span.merge(start, self.peek().span),
        };
    }

    fn parseOriginClause(self: *Parser) ParseError!?[]const ast_mod.OriginExpr {
        if (!self.eat(.kw_from)) return null;
        _ = try self.expect(.l_paren);
        var list: std.ArrayList(ast_mod.OriginExpr) = .empty;
        defer list.deinit(self.gpa);
        while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
            const sp = self.peek().span;
            const is_deref = self.eat(.star);
            const name = (try self.parseIdent()) orelse break;
            try list.append(self.gpa, .{
                .is_deref = is_deref,
                .name = name,
                .span = Span.merge(sp, self.peek().span),
            });
            if (!self.eat(.comma)) break;
        }
        _ = try self.expect(.r_paren);
        return try self.ast.dupe(ast_mod.OriginExpr, list.items);
    }

    fn parseUsesClause(self: *Parser) ParseError!?[]const SymbolId {
        if (!self.eat(.kw_uses)) return null;
        _ = try self.expect(.l_paren);
        var list: std.ArrayList(SymbolId) = .empty;
        defer list.deinit(self.gpa);
        while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
            const name = (try self.parseIdent()) orelse break;
            try list.append(self.gpa, name);
            if (!self.eat(.comma)) break;
        }
        _ = try self.expect(.r_paren);
        return try self.ast.dupe(SymbolId, list.items);
    }

    fn parseFnDecl(self: *Parser, is_pub: bool, attrs: []const ast_mod.Attribute, start_span: Span) ParseError!ast_mod.FnDecl {
        const is_unsafe = self.eat(.kw_unsafe);
        var is_extern = false;
        var extern_abi: ?SymbolId = null;
        if (self.eat(.kw_extern)) {
            is_extern = true;
            if (self.isAt(.string_lit)) {
                extern_abi = try self.internToken(self.peek());
                self.advance();
            }
        }
        _ = try self.expect(.kw_fn);
        const name = (try self.parseIdent()) orelse .empty;
        const generics = try self.parseGenericParams();

        _ = try self.expect(.l_paren);
        var params: std.ArrayList(ast_mod.FnParam) = .empty;
        defer params.deinit(self.gpa);
        while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
            const psp = self.peek().span;
            const pname = (try self.parseIdent()) orelse break;
            _ = try self.expect(.colon);
            const pty = try self.parseTypeExpr();
            try params.append(self.gpa, .{
                .name = pname,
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
        const uses_clause = try self.parseUsesClause();

        var body: ?ast_mod.ExprId = null;
        if (self.isAt(.l_brace)) {
            body = try self.parseBlockExpr();
        } else {
            _ = try self.expect(.semi);
        }

        return .{
            .is_pub = is_pub,
            .is_unsafe = is_unsafe,
            .is_extern = is_extern,
            .extern_abi = extern_abi,
            .attrs = attrs,
            .name = name,
            .generic_params = generics,
            .params = try self.ast.dupe(ast_mod.FnParam, params.items),
            .ret_type = ret_type,
            .from_clause = from_clause,
            .uses_clause = uses_clause,
            .body = body,
            .span = Span.merge(start_span, self.peek().span),
        };
    }

    fn parseStructDecl(self: *Parser, is_pub: bool, attrs: []const ast_mod.Attribute, start_span: Span) ParseError!ast_mod.StructDecl {
        var is_view = false;
        var is_linear = false;
        var is_pinned = false;
        var is_extern = false;
        var is_packed = false;
        while (true) {
            if (self.eat(.kw_view)) {
                is_view = true;
            } else if (self.eat(.kw_linear)) {
                is_linear = true;
            } else if (self.eat(.kw_pinned)) {
                is_pinned = true;
            } else if (self.eat(.kw_extern)) {
                is_extern = true;
            } else if (self.eat(.kw_packed)) {
                is_packed = true;
            } else break;
        }
        _ = try self.expect(.kw_struct);
        const name = (try self.parseIdent()) orelse .empty;
        const generics = try self.parseGenericParams();

        var packed_backing: ?ast_mod.TypeExprId = null;
        if (is_packed and self.eat(.l_paren)) {
            packed_backing = try self.parseTypeExpr();
            _ = try self.expect(.r_paren);
        }

        var fields: std.ArrayList(ast_mod.StructField) = .empty;
        defer fields.deinit(self.gpa);

        if (self.eat(.l_brace)) {
            while (!self.isAt(.r_brace) and !self.isAt(.eof)) {
                const fsp = self.peek().span;
                const fpub = self.eat(.kw_pub);
                const fname = (try self.parseIdent()) orelse break;
                _ = try self.expect(.colon);
                const fty = try self.parseTypeExpr();
                try fields.append(self.gpa, .{
                    .is_pub = fpub,
                    .name = fname,
                    .ty = fty,
                    .span = Span.merge(fsp, self.peek().span),
                });
                if (!self.eat(.comma)) break;
            }
            _ = try self.expect(.r_brace);
        } else {
            _ = self.eat(.semi);
        }

        return .{
            .is_pub = is_pub,
            .attrs = attrs,
            .is_view = is_view,
            .is_linear = is_linear,
            .is_pinned = is_pinned,
            .is_extern = is_extern,
            .packed_backing = packed_backing,
            .name = name,
            .generic_params = generics,
            .fields = try self.ast.dupe(ast_mod.StructField, fields.items),
            .span = Span.merge(start_span, self.peek().span),
        };
    }

    fn parseEnumDecl(self: *Parser, is_pub: bool, attrs: []const ast_mod.Attribute, start_span: Span) ParseError!ast_mod.EnumDecl {
        _ = try self.expect(.kw_enum);
        const name = (try self.parseIdent()) orelse .empty;
        const generics = try self.parseGenericParams();
        _ = try self.expect(.l_brace);

        var variants: std.ArrayList(ast_mod.EnumVariant) = .empty;
        defer variants.deinit(self.gpa);

        while (!self.isAt(.r_brace) and !self.isAt(.eof)) {
            const vsp = self.peek().span;
            const vname = (try self.parseIdent()) orelse break;
            var payload: std.ArrayList(ast_mod.TypeExprId) = .empty;
            defer payload.deinit(self.gpa);
            var named_fields: std.ArrayList(ast_mod.StructField) = .empty;
            defer named_fields.deinit(self.gpa);

            if (self.eat(.l_paren)) {
                while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
                    try payload.append(self.gpa, try self.parseTypeExpr());
                    if (!self.eat(.comma)) break;
                }
                _ = try self.expect(.r_paren);
            } else if (self.eat(.l_brace)) {
                while (!self.isAt(.r_brace) and !self.isAt(.eof)) {
                    const fsp = self.peek().span;
                    const fname = (try self.parseIdent()) orelse break;
                    _ = try self.expect(.colon);
                    const fty = try self.parseTypeExpr();
                    try named_fields.append(self.gpa, .{ .name = fname, .ty = fty, .span = fsp });
                    if (!self.eat(.comma)) break;
                }
                _ = try self.expect(.r_brace);
            }
            try variants.append(self.gpa, .{
                .name = vname,
                .payload_types = try self.ast.dupe(ast_mod.TypeExprId, payload.items),
                .named_fields = try self.ast.dupe(ast_mod.StructField, named_fields.items),
                .span = Span.merge(vsp, self.peek().span),
            });
            if (!self.eat(.comma)) break;
        }
        _ = try self.expect(.r_brace);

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
        const name = (try self.parseIdent()) orelse .empty;
        const generics = try self.parseGenericParams();
        _ = try self.expect(.l_brace);

        var assoc_types: std.ArrayList(ast_mod.AssocTypeDecl) = .empty;
        defer assoc_types.deinit(self.gpa);
        var methods: std.ArrayList(ast_mod.FnDecl) = .empty;
        defer methods.deinit(self.gpa);

        while (!self.isAt(.r_brace) and !self.isAt(.eof)) {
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
                _ = try self.expect(.semi);
                try assoc_types.append(self.gpa, .{
                    .name = aname,
                    .bounds = try self.ast.dupe(ast_mod.TypeBound, blist.items),
                    .default_ty = def_ty,
                    .span = Span.merge(asp, self.peek().span),
                });
            } else {
                const msp = self.peek().span;
                const mattrs = try self.parseAttributes();
                const mpub = self.eat(.kw_pub);
                const m = try self.parseFnDecl(mpub, mattrs, msp);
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
        _ = try self.expect(.kw_impl);
        const generics = try self.parseGenericParams();
        const first_ty = try self.parseTypeExpr();
        var trait_ref: ?ast_mod.TypeExprId = null;
        var target_type = first_ty;
        if (self.eat(.kw_for)) {
            trait_ref = first_ty;
            target_type = try self.parseTypeExpr();
        }
        _ = try self.expect(.l_brace);

        var assoc_types: std.ArrayList(ast_mod.AssocTypeBinding) = .empty;
        defer assoc_types.deinit(self.gpa);
        var methods: std.ArrayList(ast_mod.FnDecl) = .empty;
        defer methods.deinit(self.gpa);

        while (!self.isAt(.r_brace) and !self.isAt(.eof)) {
            if (self.isAt(.kw_type)) {
                const asp = self.peek().span;
                self.advance();
                const aname = (try self.parseIdent()) orelse break;
                _ = try self.expect(.eq);
                const aty = try self.parseTypeExpr();
                _ = try self.expect(.semi);
                try assoc_types.append(self.gpa, .{ .name = aname, .ty = aty, .span = asp });
            } else {
                const msp = self.peek().span;
                const mattrs = try self.parseAttributes();
                const mpub = self.eat(.kw_pub);
                const m = try self.parseFnDecl(mpub, mattrs, msp);
                try methods.append(self.gpa, m);
            }
        }
        _ = try self.expect(.r_brace);
        return .{
            .generic_params = generics,
            .trait_ref = trait_ref,
            .target_type = target_type,
            .assoc_types = try self.ast.dupe(ast_mod.AssocTypeBinding, assoc_types.items),
            .methods = try self.ast.dupe(ast_mod.FnDecl, methods.items),
            .span = Span.merge(start_span, self.peek().span),
        };
    }

    fn parseStaticDecl(self: *Parser, is_pub: bool, start_span: Span) ParseError!ast_mod.StaticDecl {
        const is_late = self.eat(.kw_late);
        _ = try self.expect(.kw_static);
        const is_mut = self.eat(.kw_mut);
        const name = (try self.parseIdent()) orelse .empty;
        _ = try self.expect(.colon);
        const ty = try self.parseTypeExpr();
        var init_expr: ?ast_mod.ExprId = null;
        if (self.eat(.eq)) {
            init_expr = try self.parseExpr();
        }
        _ = try self.expect(.semi);
        return .{
            .is_pub = is_pub,
            .is_mut = is_mut,
            .is_late = is_late,
            .name = name,
            .ty = ty,
            .init = init_expr,
            .span = Span.merge(start_span, self.peek().span),
        };
    }

    fn parseTypeAliasDecl(self: *Parser, is_pub: bool, start_span: Span) ParseError!ast_mod.TypeAliasDecl {
        _ = try self.expect(.kw_type);
        const name = (try self.parseIdent()) orelse .empty;
        const generics = try self.parseGenericParams();
        _ = try self.expect(.eq);
        const target = try self.parseTypeExpr();
        _ = try self.expect(.semi);
        return .{
            .is_pub = is_pub,
            .name = name,
            .generic_params = generics,
            .target = target,
            .span = Span.merge(start_span, self.peek().span),
        };
    }

    fn parsePath(self: *Parser) ParseError![]const SymbolId {
        var segs: std.ArrayList(SymbolId) = .empty;
        defer segs.deinit(self.gpa);
        const first = (try self.parseIdent()) orelse return &.{};
        try segs.append(self.gpa, first);
        while (self.eat(.colon_colon)) {
            const next_seg = (try self.parseIdent()) orelse break;
            try segs.append(self.gpa, next_seg);
        }
        return try self.ast.dupe(SymbolId, segs.items);
    }

    fn parseTypeArgs(self: *Parser) ParseError![]const ast_mod.TypeExprId {
        if (!self.eat(.lt)) return &.{};
        var args: std.ArrayList(ast_mod.TypeExprId) = .empty;
        defer args.deinit(self.gpa);
        while (!self.isAt(.gt) and !self.isAt(.shr) and !self.isAt(.eof)) {
            try args.append(self.gpa, try self.parseTypeExpr());
            if (!self.eat(.comma)) break;
        }
        // Handle `>>` closing two nested generic arg lists (e.g. `Box<Tree<T>>`)
        if (self.isAt(.shr)) {
            // Split `>>` conceptually by replacing in-place? Easier: handle via flag or mutate?
            // `self.tokens` is const, so let's handle `shr` cleanly using a pending_gt counter!
            self.advance();
            // Wait: if we have `pending_gt`, we'd need a field. Let's check below — we can add `pending_gt: u8`!
        } else {
            _ = try self.expect(.gt);
        }
        return try self.ast.dupe(ast_mod.TypeExprId, args.items);
    }

    fn parseTypeExpr(self: *Parser) ParseError!ast_mod.TypeExprId {
        const start = self.peek().span;

        if (self.eat(.bang)) {
            return try self.ast.addType(self.gpa, .{ .span = start, .kind = .never });
        }

        if (self.eat(.amp)) {
            const rkind: ast_mod.RefKind =
                if (self.eat(.kw_mut)) .exclusive else if (self.eat(.kw_out)) .out else .shared;
            const inner = try self.parseTypeExpr();
            return try self.ast.addType(self.gpa, .{
                .span = Span.merge(start, self.peek().span),
                .kind = .{ .ref_ty = .{ .kind = rkind, .inner = inner } },
            });
        }

        if (self.eat(.star)) {
            const is_mut = self.eat(.kw_mut);
            const inner = try self.parseTypeExpr();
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

        if (self.eat(.kw_impl)) {
            const for_params = if (self.eat(.kw_for)) try self.parseGenericParams() else &[_]ast_mod.GenericParam{};
            var bounds: std.ArrayList(ast_mod.TypeBound) = .empty;
            defer bounds.deinit(self.gpa);
            while (true) {
                try bounds.append(self.gpa, try self.parseTypeBound());
                if (!self.eat(.plus)) break;
            }
            return try self.ast.addType(self.gpa, .{
                .span = Span.merge(start, self.peek().span),
                .kind = .{ .impl_trait = .{
                    .for_params = for_params,
                    .bounds = try self.ast.dupe(ast_mod.TypeBound, bounds.items),
                } },
            });
        }

        if (self.eat(.kw_dyn)) {
            const for_params = if (self.eat(.kw_for)) try self.parseGenericParams() else &[_]ast_mod.GenericParam{};
            var bounds: std.ArrayList(ast_mod.TypeBound) = .empty;
            defer bounds.deinit(self.gpa);
            while (true) {
                try bounds.append(self.gpa, try self.parseTypeBound());
                if (!self.eat(.plus)) break;
            }
            return try self.ast.addType(self.gpa, .{
                .span = Span.merge(start, self.peek().span),
                .kind = .{ .dyn_trait = .{
                    .for_params = for_params,
                    .bounds = try self.ast.dupe(ast_mod.TypeBound, bounds.items),
                } },
            });
        }

        if (self.isAt(.kw_for) or self.isAt(.kw_fn)) {
            const for_params = if (self.eat(.kw_for)) try self.parseGenericParams() else &[_]ast_mod.GenericParam{};
            _ = try self.expect(.kw_fn);
            _ = try self.expect(.l_paren);
            var params: std.ArrayList(ast_mod.TypeExprId) = .empty;
            defer params.deinit(self.gpa);
            while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
                try params.append(self.gpa, try self.parseTypeExpr());
                if (!self.eat(.comma)) break;
            }
            _ = try self.expect(.r_paren);
            const ret = if (self.eat(.arrow)) try self.parseTypeExpr() else null;
            const from_c = try self.parseOriginClause();
            const uses_c = try self.parseUsesClause();
            return try self.ast.addType(self.gpa, .{
                .span = Span.merge(start, self.peek().span),
                .kind = .{ .fn_ptr = .{
                    .for_params = for_params,
                    .params = try self.ast.dupe(ast_mod.TypeExprId, params.items),
                    .ret = ret,
                    .from_clause = from_c,
                    .uses_clause = uses_c,
                } },
            });
        }

        const path = try self.parsePath();
        const args = if (self.isAt(.lt)) try self.parseTypeArgsSafe() else &[_]ast_mod.TypeExprId{};
        return try self.ast.addType(self.gpa, .{
            .span = Span.merge(start, self.peek().span),
            .kind = .{ .named = .{ .path = path, .args = args } },
        });
    }

    /// Correctly handles nested `Box<Tree<T>>` where lexer emitted `.shr` (`>>`)!
    fn consumeGt(self: *Parser) ParseError!void {
        if (self.pending_gt > 0) {
            self.pending_gt -= 1;
            return;
        }
        if (self.eat(.gt)) return;
        if (self.eat(.shr)) {
            self.pending_gt += 1;
            return;
        }
        try self.diags.addError(self.gpa, .syntax_error, self.peek().span, "expected `>` to close generic arguments", .{});
    }

    fn parseTypeArgsSafe(self: *Parser) ParseError![]const ast_mod.TypeExprId {
        _ = try self.expect(.lt);
        var args: std.ArrayList(ast_mod.TypeExprId) = .empty;
        defer args.deinit(self.gpa);
        while (self.pending_gt == 0 and !self.isAt(.gt) and !self.isAt(.shr) and !self.isAt(.eof)) {
            try args.append(self.gpa, try self.parseTypeExpr());
            if (self.pending_gt > 0 or !self.eat(.comma)) break;
        }
        try self.consumeGt();
        return try self.ast.dupe(ast_mod.TypeExprId, args.items);
    }

    fn parseBlockExpr(self: *Parser) ParseError!ast_mod.ExprId {
        const start = self.peek().span;
        _ = try self.expect(.l_brace);
        var stmts: std.ArrayList(ast_mod.StmtId) = .empty;
        defer stmts.deinit(self.gpa);
        var tail: ?ast_mod.ExprId = null;

        while (!self.isAt(.r_brace) and !self.isAt(.eof)) {
            const ssp = self.peek().span;
            if (self.eat(.kw_let)) {
                const pat = try self.parsePattern();
                const ty = if (self.eat(.colon)) try self.parseTypeExpr() else null;
                const init_e = if (self.eat(.eq)) try self.parseExpr() else null;
                _ = try self.expect(.semi);
                try stmts.append(self.gpa, try self.ast.addStmt(self.gpa, .{
                    .span = Span.merge(ssp, self.peek().span),
                    .kind = .{ .let_stmt = .{ .pattern = pat, .ty = ty, .init = init_e } },
                }));
                continue;
            }
            if (self.eat(.kw_defer)) {
                const e = try self.parseExpr();
                _ = self.eat(.semi);
                try stmts.append(self.gpa, try self.ast.addStmt(self.gpa, .{
                    .span = Span.merge(ssp, self.peek().span),
                    .kind = .{ .defer_stmt = e },
                }));
                continue;
            }
            if (self.eat(.kw_errdefer)) {
                const e = try self.parseExpr();
                _ = self.eat(.semi);
                try stmts.append(self.gpa, try self.ast.addStmt(self.gpa, .{
                    .span = Span.merge(ssp, self.peek().span),
                    .kind = .{ .errdefer_stmt = e },
                }));
                continue;
            }
            // Nested item inside block (e.g. polymorphic local `fn`)
            if (self.isAt(.kw_fn) or self.isAt(.kw_struct) or self.isAt(.kw_enum)) {
                if (try self.parseItem()) |item_id| {
                    try stmts.append(self.gpa, try self.ast.addStmt(self.gpa, .{
                        .span = Span.merge(ssp, self.peek().span),
                        .kind = .{ .item_stmt = item_id },
                    }));
                    continue;
                }
            }

            const expr = try self.parseExpr();
            const has_semi = self.eat(.semi);
            if (!has_semi and self.isAt(.r_brace)) {
                tail = expr;
                break;
            }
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
        return try self.parseBinary(1);
    }

    fn parseExprNoStruct(self: *Parser) ParseError!ast_mod.ExprId {
        const saved = self.allow_struct_lit;
        self.allow_struct_lit = false;
        defer self.allow_struct_lit = saved;
        return try self.parseExpr();
    }

    fn binPrecedence(kind: TokenKind) ?struct { prec: u8, op: ast_mod.BinaryOp, right_assoc: bool } {
        return switch (kind) {
            .eq => .{ .prec = 1, .op = .assign, .right_assoc = true },
            .plus_eq => .{ .prec = 1, .op = .add_assign, .right_assoc = true },
            .minus_eq => .{ .prec = 1, .op = .sub_assign, .right_assoc = true },
            .star_eq => .{ .prec = 1, .op = .mul_assign, .right_assoc = true },
            .slash_eq => .{ .prec = 1, .op = .div_assign, .right_assoc = true },
            .pipe_pipe => .{ .prec = 2, .op = .log_or, .right_assoc = false },
            .amp_amp => .{ .prec = 3, .op = .log_and, .right_assoc = false },
            .eq_eq => .{ .prec = 4, .op = .eq, .right_assoc = false },
            .bang_eq => .{ .prec = 4, .op = .ne, .right_assoc = false },
            .lt => .{ .prec = 4, .op = .lt, .right_assoc = false },
            .lt_eq => .{ .prec = 4, .op = .le, .right_assoc = false },
            .gt => .{ .prec = 4, .op = .gt, .right_assoc = false },
            .gt_eq => .{ .prec = 4, .op = .ge, .right_assoc = false },
            .pipe => .{ .prec = 5, .op = .bit_or, .right_assoc = false },
            .caret => .{ .prec = 6, .op = .bit_xor, .right_assoc = false },
            .amp => .{ .prec = 7, .op = .bit_and, .right_assoc = false },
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
        while (true) {
            if (self.isAt(.kw_as) and min_prec <= 11) {
                self.advance();
                const ty = try self.parseTypeExpr();
                const sp = Span.merge(self.ast.exprs.items[lhs.index()].span, self.peek().span);
                lhs = try self.ast.addExpr(self.gpa, .{
                    .span = sp,
                    .kind = .{ .ascribe = .{ .expr = lhs, .ty = ty } },
                });
                continue;
            }
            const info = binPrecedence(self.peek().kind) orelse break;
            if (info.prec < min_prec) break;
            self.advance();
            const next_min = if (info.right_assoc) info.prec else info.prec + 1;
            const rhs = try self.parseBinary(next_min);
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
        if (self.eat(.bang)) {
            const inner = try self.parseUnary();
            return try self.ast.addExpr(self.gpa, .{
                .span = Span.merge(start, self.peek().span),
                .kind = .{ .unary = .{ .op = .not, .operand = inner } },
            });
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
                if (self.eat(.l_paren)) {
                    const args = try self.parseArgList();
                    expr = try self.ast.addExpr(self.gpa, .{
                        .span = Span.merge(self.ast.exprs.items[expr.index()].span, self.peek().span),
                        .kind = .{ .method_call = .{ .receiver = expr, .method = name, .args = args } },
                    });
                } else {
                    expr = try self.ast.addExpr(self.gpa, .{
                        .span = Span.merge(self.ast.exprs.items[expr.index()].span, self.peek().span),
                        .kind = .{ .field = .{ .base = expr, .name = name } },
                    });
                }
            } else if (self.eat(.l_paren)) {
                const args = try self.parseArgList();
                expr = try self.ast.addExpr(self.gpa, .{
                    .span = Span.merge(self.ast.exprs.items[expr.index()].span, self.peek().span),
                    .kind = .{ .call = .{ .callee = expr, .args = args } },
                });
            } else if (self.eat(.l_bracket)) {
                const idx = try self.parseExpr();
                _ = try self.expect(.r_bracket);
                expr = try self.ast.addExpr(self.gpa, .{
                    .span = Span.merge(self.ast.exprs.items[expr.index()].span, self.peek().span),
                    .kind = .{ .index = .{ .base = expr, .idx = idx } },
                });
            } else break;
        }
        return expr;
    }

    fn parseArgList(self: *Parser) ParseError![]const ast_mod.ExprId {
        var args: std.ArrayList(ast_mod.ExprId) = .empty;
        defer args.deinit(self.gpa);
        const saved = self.allow_struct_lit;
        self.allow_struct_lit = true;
        defer self.allow_struct_lit = saved;
        while (!self.isAt(.r_paren) and !self.isAt(.eof)) {
            try args.append(self.gpa, try self.parseExpr());
            if (!self.eat(.comma)) break;
        }
        _ = try self.expect(.r_paren);
        return try self.ast.dupe(ast_mod.ExprId, args.items);
    }

    fn parsePrimary(self: *Parser) ParseError!ast_mod.ExprId {
        const t = self.peek();
        switch (t.kind) {
            .int_lit => {
                self.advance();
                const val = parseIntLiteral(self.tokenText(t));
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
                const cond = try self.parseExprNoStruct();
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
                const scrutinee = try self.parseExprNoStruct();
                _ = try self.expect(.l_brace);
                var arms: std.ArrayList(ast_mod.MatchArm) = .empty;
                defer arms.deinit(self.gpa);
                while (!self.isAt(.r_brace) and !self.isAt(.eof)) {
                    const asp = self.peek().span;
                    const pat = try self.parsePattern();
                    const guard = if (self.eat(.kw_if)) try self.parseExpr() else null;
                    _ = try self.expect(.fat_arrow);
                    const body = try self.parseExpr();
                    _ = self.eat(.comma);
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
                const cond = try self.parseExprNoStruct();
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
                const iter = try self.parseExprNoStruct();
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
            .kw_move, .pipe, .pipe_pipe => {
                const is_move = self.eat(.kw_move);
                var params: std.ArrayList(ast_mod.ClosureParam) = .empty;
                defer params.deinit(self.gpa);
                if (self.eat(.pipe_pipe)) {
                    // zero params
                } else {
                    _ = try self.expect(.pipe);
                    while (!self.isAt(.pipe) and !self.isAt(.eof)) {
                        const psp = self.peek().span;
                        const pname = (try self.parseIdent()) orelse break;
                        const pty = if (self.eat(.colon)) try self.parseTypeExpr() else null;
                        try params.append(self.gpa, .{ .name = pname, .ty = pty, .span = psp });
                        if (!self.eat(.comma)) break;
                    }
                    _ = try self.expect(.pipe);
                }
                const ret_ty = if (self.eat(.arrow)) try self.parseTypeExpr() else null;
                const body = try self.parseExpr();
                return try self.ast.addExpr(self.gpa, .{
                    .span = Span.merge(t.span, self.peek().span),
                    .kind = .{ .closure = .{
                        .is_move = is_move,
                        .params = try self.ast.dupe(ast_mod.ClosureParam, params.items),
                        .ret_type = ret_ty,
                        .body = body,
                    } },
                });
            },
            .l_paren => {
                self.advance();
                if (self.eat(.r_paren)) {
                    return try self.ast.addExpr(self.gpa, .{ .span = Span.merge(t.span, self.peek().span), .kind = .unit_lit });
                }
                const first = try self.parseExpr();
                if (self.eat(.colon)) {
                    // Type ascription `(e : σ)`
                    const ty = try self.parseTypeExpr();
                    _ = try self.expect(.r_paren);
                    return try self.ast.addExpr(self.gpa, .{
                        .span = Span.merge(t.span, self.peek().span),
                        .kind = .{ .ascribe = .{ .expr = first, .ty = ty } },
                    });
                }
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
                    try elems.append(self.gpa, try self.parseExpr());
                    if (!self.eat(.comma)) break;
                }
                _ = try self.expect(.r_bracket);
                return try self.ast.addExpr(self.gpa, .{
                    .span = Span.merge(t.span, self.peek().span),
                    .kind = .{ .array_lit = try self.ast.dupe(ast_mod.ExprId, elems.items) },
                });
            },
            .ident => {
                const path = try self.parsePath();
                if (self.allow_struct_lit and self.isAt(.l_brace) and self.looksLikeStructLit()) {
                    self.advance(); // {
                    var fields: std.ArrayList(ast_mod.StructFieldInit) = .empty;
                    defer fields.deinit(self.gpa);
                    while (!self.isAt(.r_brace) and !self.isAt(.eof)) {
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
                    _ = try self.expect(.r_brace);
                    return try self.ast.addExpr(self.gpa, .{
                        .span = Span.merge(t.span, self.peek().span),
                        .kind = .{ .struct_lit = .{
                            .path = path,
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

    fn looksLikeStructLit(self: *const Parser) bool {
        // `{}` or `{ ident : ... }` or `{ ident , ... }` or `{ ident }`
        if (self.peekAt(1).kind == .r_brace) return true;
        if (self.peekAt(1).kind == .ident) {
            const k2 = self.peekAt(2).kind;
            return k2 == .colon or k2 == .comma or k2 == .r_brace;
        }
        return false;
    }

    fn parsePattern(self: *Parser) ParseError!ast_mod.PatternId {
        const start = self.peek().span;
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
            const val = parseIntLiteral(self.tokenText(self.peek()));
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

        const path = try self.parsePath();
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
                .kind = .{ .variant_tuple = .{
                    .path = path,
                    .elems = try self.ast.dupe(ast_mod.PatternId, elems.items),
                } },
            });
        }
        if (self.eat(.l_brace)) {
            var fields: std.ArrayList(ast_mod.PatternField) = .empty;
            defer fields.deinit(self.gpa);
            var has_rest = false;
            while (!self.isAt(.r_brace) and !self.isAt(.eof)) {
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
            _ = try self.expect(.r_brace);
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
            // Single lowercase ident vs uppercase variant path is disambiguated in resolve layer;
            // we keep single-segment uppercase as path or ident cleanly via resolve!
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

fn parseIntLiteral(text: []const u8) u64 {
    var clean_buf: [64]u8 = undefined;
    var n: usize = 0;
    for (text) |c| {
        if (c == '_') continue;
        if (n < clean_buf.len) {
            clean_buf[n] = c;
            n += 1;
        }
    }
    const clean = clean_buf[0..n];
    if (clean.len > 2 and clean[0] == '0' and (clean[1] == 'x' or clean[1] == 'X')) {
        return std.fmt.parseInt(u64, clean[2..], 16) catch 0;
    }
    if (clean.len > 2 and clean[0] == '0' and (clean[1] == 'b' or clean[1] == 'B')) {
        return std.fmt.parseInt(u64, clean[2..], 2) catch 0;
    }
    return std.fmt.parseInt(u64, clean, 10) catch 0;
}

test "Parser parses all key examples from mutual design doc v0.1" {
    const gpa = std.testing.allocator;
    const sample =
        \\enum Tree<T> {
        \\    Leaf,
        \\    Node(Box<Tree<T>>, T, Box<Tree<T>>),
        \\}
        \\fn insert<T: Ord>(t: Box<Tree<T>>, x: T) -> Box<Tree<T>> {
        \\    match *t {
        \\        Leaf => Box::new(Node(Box::new(Leaf), x, Box::new(Leaf))),
        \\        Node(l, v, r) =>
        \\            if x < v { Box::new(Node(insert(l, x), v, r)) }
        \\            else { Box::new(Node(l, v, insert(r, x))) },
        \\    }
        \\}
        \\fn longest(a: &str, b: &str) -> &str {
        \\    if a.len() >= b.len() { a } else { b }
        \\}
        \\fn head<T>(v: &Vec<T>, log: &mut Vec<u32>) -> &T from(v) {
        \\    log.push(1);
        \\    &v[0]
        \\}
        \\struct Idx<B> { i: usize }
        \\view struct Arr<B, T> { s: &[T] }
        \\fn with_arr<T, R>(s: &[T], k: impl for<B> FnOnce(Arr<B, T>) -> R) -> R;
        \\impl<B, T> Arr<B, T> {
        \\    fn check(self: &Self, i: usize) -> Option<Idx<B>>;
        \\    fn get(self: &Self, i: Idx<B>) -> &T from(*self);
        \\}
        \\linear struct IrqOff { saved: usize }
        \\fn irq_save() -> IrqOff { IrqOff { saved: unsafe { arch::cli_save() } } }
        \\fn irq_restore(t: IrqOff) { let IrqOff { saved } = t; unsafe { arch::restore(saved) } }
        \\trait Iterator {
        \\    type Item: ?Escape;
        \\    fn next(self: &mut Self) -> Option<Self::Item> from(*self);
        \\}
        \\trait LendingIterator {
        \\    type Item: ?Escape;
        \\    fn next(self: &mut Self) -> Option<Self::Item> from(self);
        \\}
        \\#[interrupt(uart0)]
        \\fn on_rx() {}
        \\static mut TICKS: u64 = 0;
        \\late static CONFIG: u32;
        \\packed struct LineStatus(u8) {
        \\    data_ready: bool,
        \\    overrun: bool,
        \\    _r0: u3,
        \\    thr_empty: bool,
        \\    _r1: u2,
        \\}
        \\extern struct Uart16550 {
        \\    data: Reg<u8, RW>,
        \\    ier: Reg<u8, RW>,
        \\    _pad: [u8; 3],
        \\    lsr: Reg<LineStatus, RO>,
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
    try std.testing.expectEqual(@as(usize, 18), ast.top_level_items.items.len);
}
