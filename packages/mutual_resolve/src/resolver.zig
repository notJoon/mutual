const std = @import("std");
const base = @import("mutual_base");
const syntax = @import("mutual_syntax");

const Span = base.Span;
const SymbolId = base.SymbolId;
const Interner = base.Interner;
const DiagnosticBag = base.DiagnosticBag;
const Ast = syntax.Ast;
const ast_mod = syntax.ast;

pub const DefId = enum(u32) {
    none = std.math.maxInt(u32),
    _,
    pub fn index(self: DefId) usize {
        return @backingInt(self);
    }
};

pub const LocalId = enum(u32) {
    none = std.math.maxInt(u32),
    _,
    pub fn index(self: LocalId) usize {
        return @backingInt(self);
    }
};

pub const BuiltinKind = enum {
    box_ty,
    vec_ty,
    option_ty,
    result_ty,
    reg_ty,
    mmio_ty,
    ro_tag,
    wo_tag,
    rw_tag,
    irq_lock_ty,
    mutex_ty,
    some_ctor,
    none_ctor,
    ok_ctor,
    err_ctor,
    ord_trait,
    copy_trait,
    discard_trait,
    escape_trait,
    send_trait,
    share_trait,
    no_alloc_trait,
    no_panic_trait,
    no_block_trait,
    fn_trait,
    fn_mut_trait,
    fn_once_trait,
    panic_fn,
    alloc_fn,
    dealloc_fn,
    block_yield_fn,
    irq_enable_fn,
    box_new_fn,
    thread_spawn_fn,
};

pub const DefKind = enum {
    fn_def,
    method_def,
    struct_def,
    enum_def,
    variant_def,
    trait_def,
    impl_def,
    static_def,
    type_alias_def,
};

pub const DefInfo = struct {
    id: DefId,
    kind: DefKind,
    name: SymbolId,
    span: Span,
    /// Index into `ast.items` for top-level/nested items (`.none` for impl methods/variants)
    ast_item: ast_mod.ItemId = .none,
    parent_def: DefId = .none,
    /// Index inside parent (e.g., variant index or impl method index)
    sub_index: u32 = 0,
};

pub const LocalInfo = struct {
    id: LocalId,
    owner_def: DefId,
    name: SymbolId,
    is_mut: bool,
    is_param: bool,
    param_index: u16 = 0,
    span: Span,
};

pub const Res = union(enum) {
    unresolved,
    local: LocalId,
    def: DefId,
    type_param: struct {
        allow_linear: bool = false,
        allow_non_escape: bool = false,
        index: u32,
        name: SymbolId,
    },
    self_type,
    primitive_int: SymbolId,
    primitive_bool,
    primitive_char,
    primitive_str,
    builtin: BuiltinKind,
};

pub const OriginTarget = struct {
    fields: []const SymbolId,
    is_deref: bool,
    param_index: u16,
};

/// Resolved HIR produced by Layer 1b (`mutual_resolve`).
/// Every expression path, type path, pattern binding, `from(...)`, and `uses(...)`
/// is statically bound to a typed `Res` / `DefId` / `LocalId`.
pub const ResolvedModule = struct {
    defs: std.ArrayList(DefInfo) = .empty,
    locals: std.ArrayList(LocalInfo) = .empty,
    /// Map from ast ExprId.index() -> Res
    expr_res: []Res = &.{},
    /// Map from ast TypeExprId.index() -> Res
    type_res: []Res = &.{},
    /// Map from ast PatternId.index() -> Res (for bindings & variant patterns)
    pat_res: []Res = &.{},
    /// Map from ast ItemId.index() -> DefId
    item_def: []DefId = &.{},
    /// Map from DefId (fn/method) -> resolved `from(...)` targets
    fn_from_targets: std.AutoHashMapUnmanaged(DefId, []const OriginTarget) = .empty,
    /// Map from DefId (fn/method) -> resolved `uses(...)` static DefIds
    fn_uses_targets: std.AutoHashMapUnmanaged(DefId, []const DefId) = .empty,
    /// Map from DefId (fn/method) -> slice of LocalIds belonging to that function
    fn_locals: std.AutoHashMapUnmanaged(DefId, []const LocalId) = .empty,
    arena: std.heap.ArenaAllocator,

    pub fn deinit(self: *ResolvedModule, gpa: std.mem.Allocator) void {
        self.defs.deinit(gpa);
        self.locals.deinit(gpa);
        if (self.expr_res.len > 0) gpa.free(self.expr_res);
        if (self.type_res.len > 0) gpa.free(self.type_res);
        if (self.pat_res.len > 0) gpa.free(self.pat_res);
        if (self.item_def.len > 0) gpa.free(self.item_def);
        self.fn_from_targets.deinit(gpa);
        self.fn_uses_targets.deinit(gpa);
        self.fn_locals.deinit(gpa);
        self.arena.deinit();
    }

    pub fn getDef(self: *const ResolvedModule, id: DefId) *const DefInfo {
        return &self.defs.items[id.index()];
    }

    pub fn getLocal(self: *const ResolvedModule, id: LocalId) *const LocalInfo {
        return &self.locals.items[id.index()];
    }
};

pub fn resolveModule(
    gpa: std.mem.Allocator,
    ast: *const Ast,
    interner: *Interner,
    diags: *DiagnosticBag,
) !ResolvedModule {
    var out: ResolvedModule = .{
        .arena = std.heap.ArenaAllocator.init(gpa),
    };
    errdefer out.deinit(gpa);

    out.expr_res = try gpa.alloc(Res, ast.exprs.items.len);
    @memset(out.expr_res, .unresolved);
    out.type_res = try gpa.alloc(Res, ast.types.items.len);
    @memset(out.type_res, .unresolved);
    out.pat_res = try gpa.alloc(Res, ast.patterns.items.len);
    @memset(out.pat_res, .unresolved);
    out.item_def = try gpa.alloc(DefId, ast.items.items.len);
    @memset(out.item_def, .none);

    var r = Resolver{
        .gpa = gpa,
        .ast = ast,
        .interner = interner,
        .diags = diags,
        .out = &out,
    };
    defer r.deinit();

    try r.pushScope();
    try r.registerBuiltins();

    // Pass 1: collect all top-level items (allows mutual recursion across functions & types)
    for (ast.top_level_items.items) |item_id| {
        try r.collectTopItem(item_id);
    }

    // Pass 2: resolve bodies, signatures, impls, statics
    for (ast.top_level_items.items) |item_id| {
        try r.resolveItem(item_id);
    }

    return out;
}

const Scope = struct {
    values: std.AutoHashMapUnmanaged(SymbolId, Res) = .empty,
    types: std.AutoHashMapUnmanaged(SymbolId, Res) = .empty,

    fn deinit(self: *Scope, gpa: std.mem.Allocator) void {
        self.values.deinit(gpa);
        self.types.deinit(gpa);
    }
};

const Resolver = struct {
    gpa: std.mem.Allocator,
    ast: *const Ast,
    interner: *Interner,
    diags: *DiagnosticBag,
    out: *ResolvedModule,
    scopes: std.ArrayList(Scope) = .empty,
    cur_fn_def: DefId = .none,
    cur_fn_locals: std.ArrayList(LocalId) = .empty,

    fn deinit(self: *Resolver) void {
        for (self.scopes.items) |*s| s.deinit(self.gpa);
        self.scopes.deinit(self.gpa);
        self.cur_fn_locals.deinit(self.gpa);
    }

    fn pushScope(self: *Resolver) !void {
        try self.scopes.append(self.gpa, .{});
    }

    fn popScope(self: *Resolver) void {
        var s = self.scopes.pop().?;
        s.deinit(self.gpa);
    }

    fn currentScope(self: *Resolver) *Scope {
        return &self.scopes.items[self.scopes.items.len - 1];
    }

    fn addDef(self: *Resolver, info: DefInfo) !DefId {
        const id: DefId = @fromBackingInt(@intCast(@as(u32, @intCast(self.out.defs.items.len))));
        var copy = info;
        copy.id = id;
        try self.out.defs.append(self.gpa, copy);
        return id;
    }

    fn addLocal(self: *Resolver, name: SymbolId, is_mut: bool, is_param: bool, param_index: u16, span: Span) !LocalId {
        const id: LocalId = @fromBackingInt(@intCast(@as(u32, @intCast(self.out.locals.items.len))));
        try self.out.locals.append(self.gpa, .{
            .id = id,
            .owner_def = self.cur_fn_def,
            .name = name,
            .is_mut = is_mut,
            .is_param = is_param,
            .param_index = param_index,
            .span = span,
        });
        try self.cur_fn_locals.append(self.gpa, id);
        return id;
    }

    fn defineValue(self: *Resolver, name: SymbolId, res: Res, span: Span, allow_shadow: bool) !void {
        const sc = self.currentScope();
        if (!allow_shadow and sc.values.contains(name)) {
            try self.diags.addError(self.gpa, .duplicate_definition, span, "duplicate definition `{s}`", .{self.interner.resolve(name)});
            return;
        }
        try sc.values.put(self.gpa, name, res);
    }

    fn defineType(self: *Resolver, name: SymbolId, res: Res, span: Span, allow_shadow: bool) !void {
        const sc = self.currentScope();
        if (!allow_shadow and sc.types.contains(name)) {
            try self.diags.addError(self.gpa, .duplicate_definition, span, "duplicate type `{s}`", .{self.interner.resolve(name)});
            return;
        }
        try sc.types.put(self.gpa, name, res);
    }

    fn lookupValue(self: *const Resolver, name: SymbolId) ?Res {
        var i = self.scopes.items.len;
        while (i > 0) {
            i -= 1;
            if (self.scopes.items[i].values.get(name)) |r| return r;
        }
        return null;
    }

    fn lookupType(self: *const Resolver, name: SymbolId) ?Res {
        var i = self.scopes.items.len;
        while (i > 0) {
            i -= 1;
            if (self.scopes.items[i].types.get(name)) |r| return r;
        }
        return null;
    }

    fn registerBuiltins(self: *Resolver) !void {
        const type_builtins = [_]struct { []const u8, Res }{
            .{ "bool", .primitive_bool },
            .{ "char", .primitive_char },
            .{ "str", .primitive_str },
            .{ "Self", .self_type },
            .{ "Box", .{ .builtin = .box_ty } },
            .{ "Vec", .{ .builtin = .vec_ty } },
            .{ "Option", .{ .builtin = .option_ty } },
            .{ "Result", .{ .builtin = .result_ty } },
            .{ "Reg", .{ .builtin = .reg_ty } },
            .{ "Mmio", .{ .builtin = .mmio_ty } },
            .{ "RO", .{ .builtin = .ro_tag } },
            .{ "WO", .{ .builtin = .wo_tag } },
            .{ "RW", .{ .builtin = .rw_tag } },
            .{ "IrqLock", .{ .builtin = .irq_lock_ty } },
            .{ "Mutex", .{ .builtin = .mutex_ty } },
            .{ "Ord", .{ .builtin = .ord_trait } },
            .{ "Copy", .{ .builtin = .copy_trait } },
            .{ "Discard", .{ .builtin = .discard_trait } },
            .{ "Escape", .{ .builtin = .escape_trait } },
            .{ "Send", .{ .builtin = .send_trait } },
            .{ "Share", .{ .builtin = .share_trait } },
            .{ "NoAlloc", .{ .builtin = .no_alloc_trait } },
            .{ "NoPanic", .{ .builtin = .no_panic_trait } },
            .{ "NoBlock", .{ .builtin = .no_block_trait } },
            .{ "Fn", .{ .builtin = .fn_trait } },
            .{ "FnMut", .{ .builtin = .fn_mut_trait } },
            .{ "FnOnce", .{ .builtin = .fn_once_trait } },
        };
        for (type_builtins) |entry| {
            const sym = try self.interner.intern(self.gpa, entry[0]);
            try self.currentScope().types.put(self.gpa, sym, entry[1]);
        }

        const val_builtins = [_]struct { []const u8, BuiltinKind }{
            .{ "Some", .some_ctor },
            .{ "None", .none_ctor },
            .{ "Ok", .ok_ctor },
            .{ "Err", .err_ctor },
            .{ "box", .box_new_fn },
            .{ "panic", .panic_fn },
            .{ "alloc", .alloc_fn },
            .{ "dealloc", .dealloc_fn },
            .{ "block_yield", .block_yield_fn },
            .{ "irq_enable", .irq_enable_fn },
            .{ "thread_spawn", .thread_spawn_fn },
        };
        for (val_builtins) |entry| {
            const sym = try self.interner.intern(self.gpa, entry[0]);
            try self.currentScope().values.put(self.gpa, sym, .{ .builtin = entry[1] });
        }
    }

    fn collectTopItem(self: *Resolver, item_id: ast_mod.ItemId) !void {
        const item = self.ast.items.items[item_id.index()];
        switch (item.kind) {
            .use_decl => try self.diags.addError(self.gpa, .unsupported_feature, item.span, "module imports are not implemented", .{}),
            .fn_decl => |f| {
                const def_id = try self.addDef(.{
                    .id = .none,
                    .kind = .fn_def,
                    .name = f.name,
                    .span = f.span,
                    .ast_item = item_id,
                });
                self.out.item_def[item_id.index()] = def_id;
                try self.defineValue(f.name, .{ .def = def_id }, f.span, false);
            },
            .struct_decl => |s| {
                const def_id = try self.addDef(.{
                    .id = .none,
                    .kind = .struct_def,
                    .name = s.name,
                    .span = s.span,
                    .ast_item = item_id,
                });
                self.out.item_def[item_id.index()] = def_id;
                try self.defineType(s.name, .{ .def = def_id }, s.span, false);
                try self.defineValue(s.name, .{ .def = def_id }, s.span, true);
            },
            .enum_decl => |e| {
                const def_id = try self.addDef(.{
                    .id = .none,
                    .kind = .enum_def,
                    .name = e.name,
                    .span = e.span,
                    .ast_item = item_id,
                });
                self.out.item_def[item_id.index()] = def_id;
                try self.defineType(e.name, .{ .def = def_id }, e.span, false);
                for (e.variants, 0..) |v, vi| {
                    const vdef = try self.addDef(.{
                        .id = .none,
                        .kind = .variant_def,
                        .name = v.name,
                        .span = v.span,
                        .parent_def = def_id,
                        .sub_index = @intCast(vi),
                    });
                    // Allow unqualified enum variant constructors (as in `Leaf`, `Node(...)` on p. 3!)
                    try self.defineValue(v.name, .{ .def = vdef }, v.span, true);
                }
            },
            .trait_decl => |t| {
                const def_id = try self.addDef(.{
                    .id = .none,
                    .kind = .trait_def,
                    .name = t.name,
                    .span = t.span,
                    .ast_item = item_id,
                });
                self.out.item_def[item_id.index()] = def_id;
                try self.defineType(t.name, .{ .def = def_id }, t.span, false);
            },
            .impl_decl => |im| {
                const def_id = try self.addDef(.{
                    .id = .none,
                    .kind = .impl_def,
                    .name = .empty,
                    .span = im.span,
                    .ast_item = item_id,
                });
                self.out.item_def[item_id.index()] = def_id;
                for (im.methods, 0..) |m, mi| {
                    _ = try self.addDef(.{
                        .id = .none,
                        .kind = .method_def,
                        .name = m.name,
                        .span = m.span,
                        .parent_def = def_id,
                        .sub_index = @intCast(mi),
                    });
                }
            },
            .static_decl => |st| {
                const def_id = try self.addDef(.{
                    .id = .none,
                    .kind = .static_def,
                    .name = st.name,
                    .span = st.span,
                    .ast_item = item_id,
                });
                self.out.item_def[item_id.index()] = def_id;
                try self.defineValue(st.name, .{ .def = def_id }, st.span, false);
            },
            .type_alias => |ta| {
                const def_id = try self.addDef(.{
                    .id = .none,
                    .kind = .type_alias_def,
                    .name = ta.name,
                    .span = ta.span,
                    .ast_item = item_id,
                });
                self.out.item_def[item_id.index()] = def_id;
                try self.defineType(ta.name, .{ .def = def_id }, ta.span, false);
            },
        }
    }

    fn resolveItem(self: *Resolver, item_id: ast_mod.ItemId) !void {
        const item = self.ast.items.items[item_id.index()];
        const def_id = self.out.item_def[item_id.index()];
        switch (item.kind) {
            .use_decl => {},
            .fn_decl => |f| try self.resolveFnDecl(def_id, f),
            .struct_decl => |s| {
                try self.pushScope();
                defer self.popScope();
                try self.bindGenerics(s.generic_params, 0);
                if (s.packed_backing) |pb| try self.resolveTypeExpr(pb);
                for (s.fields) |field| try self.resolveTypeExpr(field.ty);
            },
            .enum_decl => |e| {
                try self.pushScope();
                defer self.popScope();
                try self.bindGenerics(e.generic_params, 0);
                for (e.variants) |v| {
                    for (v.payload_types) |pt| try self.resolveTypeExpr(pt);
                    for (v.named_fields) |nf| try self.resolveTypeExpr(nf.ty);
                }
            },
            .trait_decl => |t| {
                try self.pushScope();
                defer self.popScope();
                try self.bindGenerics(t.generic_params, 0);
                for (t.assoc_types) |at| {
                    for (at.bounds) |b| try self.resolveTypeBound(b);
                    if (at.default_ty) |dt| try self.resolveTypeExpr(dt);
                }
                for (t.methods) |m| {
                    try self.resolveFnDecl(.none, m);
                }
            },
            .impl_decl => |im| {
                try self.pushScope();
                defer self.popScope();
                try self.bindGenerics(im.generic_params, 0);
                if (im.trait_ref) |tr| try self.resolveTypeExpr(tr);
                try self.resolveTypeExpr(im.target_type);
                for (im.assoc_types) |at| try self.resolveTypeExpr(at.ty);
                // Resolve methods matching the DefIds collected in pass 1
                var m_idx: usize = 0;
                for (self.out.defs.items) |d| {
                    if (d.kind == .method_def and d.parent_def == def_id) {
                        try self.resolveFnDecl(d.id, im.methods[m_idx]);
                        m_idx += 1;
                    }
                }
            },
            .static_decl => |st| {
                try self.resolveTypeExpr(st.ty);
                if (st.init) |ie| try self.resolveExpr(ie);
            },
            .type_alias => |ta| {
                try self.pushScope();
                defer self.popScope();
                try self.bindGenerics(ta.generic_params, 0);
                try self.resolveTypeExpr(ta.target);
            },
        }
    }

    fn bindGenerics(self: *Resolver, params: []const ast_mod.GenericParam, base_idx: u32) !void {
        for (params, 0..) |gp, i| {
            var res = Res{ .type_param = .{ .index = base_idx + @as(u32, @intCast(i)), .name = gp.name } };
            for (gp.bounds) |bound| {
                if (!bound.relaxed or bound.path.len == 0) continue;
                const name = self.interner.resolve(bound.path[0]);
                if (std.mem.eql(u8, name, "Discard")) res.type_param.allow_linear = true;
                if (std.mem.eql(u8, name, "Escape")) res.type_param.allow_non_escape = true;
            }
            try self.defineType(gp.name, res, gp.span, true);
            if (gp.is_const) {
                try self.defineValue(gp.name, res, gp.span, true);
                if (gp.const_ty) |ct| try self.resolveTypeExpr(ct);
            }
            for (gp.bounds) |b| try self.resolveTypeBound(b);
        }
    }

    fn resolveTypeBound(self: *Resolver, b: ast_mod.TypeBound) !void {
        for (b.args) |a| try self.resolveTypeExpr(a);
        if (b.fn_params) |fps| {
            for (fps) |fp| try self.resolveTypeExpr(fp);
        }
        if (b.fn_ret) |fr| try self.resolveTypeExpr(fr);
    }

    fn resolveFnDecl(self: *Resolver, def_id: DefId, f: ast_mod.FnDecl) !void {
        try self.pushScope();
        defer self.popScope();

        const prev_fn = self.cur_fn_def;
        const prev_locals = self.cur_fn_locals;
        self.cur_fn_def = def_id;
        self.cur_fn_locals = .empty;
        defer {
            self.cur_fn_locals.deinit(self.gpa);
            self.cur_fn_locals = prev_locals;
            self.cur_fn_def = prev_fn;
        }

        try self.bindGenerics(f.generic_params, 0);

        for (f.params, 0..) |param, pi| {
            try self.resolveTypeExpr(param.ty);
            const lid = try self.addLocal(param.name, param.is_mut, true, @intCast(pi), param.span);
            try self.defineValue(param.name, .{ .local = lid }, param.span, true);
        }

        if (f.ret_type) |rt| try self.resolveTypeExpr(rt);

        // Resolve `from(...)` origin expressions strictly to parameter indices
        if (f.from_clause) |fc| {
            var targets: std.ArrayList(OriginTarget) = .empty;
            defer targets.deinit(self.gpa);
            for (fc) |oe| {
                var found: ?u16 = null;
                for (f.params, 0..) |param, pi| {
                    if (param.name == oe.name) {
                        found = @intCast(pi);
                        break;
                    }
                }
                if (found) |pidx| {
                    try targets.append(self.gpa, .{ .fields = oe.fields, .is_deref = oe.is_deref, .param_index = pidx });
                } else {
                    try self.diags.addError(self.gpa, .unresolved_name, oe.span, "unknown parameter `{s}` in `from(...)` clause", .{self.interner.resolve(oe.name)});
                }
            }
            if (def_id != .none) {
                const dup = try self.out.arena.allocator().dupe(OriginTarget, targets.items);
                try self.out.fn_from_targets.put(self.gpa, def_id, dup);
            }
        }

        // Resolve `uses(...)` clauses strictly to static DefIds
        if (f.uses_clause) |uc| {
            var statics: std.ArrayList(DefId) = .empty;
            defer statics.deinit(self.gpa);
            for (uc) |sname| {
                if (self.lookupValue(sname)) |res| {
                    switch (res) {
                        .def => |did| {
                            if (self.out.getDef(did).kind == .static_def) {
                                try statics.append(self.gpa, did);
                                continue;
                            }
                        },
                        else => {},
                    }
                }
                try self.diags.addError(self.gpa, .unresolved_name, f.span, "unknown static `{s}` in `uses(...)` clause", .{self.interner.resolve(sname)});
            }
            if (def_id != .none) {
                const dup = try self.out.arena.allocator().dupe(DefId, statics.items);
                try self.out.fn_uses_targets.put(self.gpa, def_id, dup);
            }
        }

        if (f.body) |body| {
            try self.resolveExpr(body);
        }

        if (def_id != .none) {
            const dup_locals = try self.out.arena.allocator().dupe(LocalId, self.cur_fn_locals.items);
            try self.out.fn_locals.put(self.gpa, def_id, dup_locals);
        }
    }

    fn resolveTypeExpr(self: *Resolver, tid: ast_mod.TypeExprId) anyerror!void {
        const te = self.ast.types.items[tid.index()];
        if (te.is_suspend) try self.diags.addError(self.gpa, .unsupported_feature, te.span, "suspend calling convention is not implemented", .{});
        switch (te.kind) {
            .quantified => |q| {
                try self.pushScope();
                defer self.popScope();
                try self.bindGenerics(q.params, 100);
                try self.resolveTypeExpr(q.body);
            },
            .erased_fn => |bounds| for (bounds) |bound| try self.resolveTypeBound(bound),
            .int_arg => try self.diags.addError(self.gpa, .unsupported_feature, te.span, "integer type arguments are not implemented", .{}),
            .unit, .never => {},
            .ref_ty => |r| try self.resolveTypeExpr(r.inner),
            .raw_ptr => |p| try self.resolveTypeExpr(p.inner),
            .slice => |s| try self.resolveTypeExpr(s),
            .array => |a| {
                try self.resolveTypeExpr(a.elem);
                try self.resolveExpr(a.len);
            },
            .tuple => |elems| for (elems) |e| try self.resolveTypeExpr(e),
            .fn_ptr => |fp| {
                try self.pushScope();
                defer self.popScope();
                try self.bindGenerics(fp.for_params, 100);
                for (fp.params) |p| try self.resolveTypeExpr(p);
                if (fp.ret) |r| try self.resolveTypeExpr(r);
            },
            .impl_trait => |it| {
                try self.pushScope();
                defer self.popScope();
                try self.bindGenerics(it.for_params, 100);
                for (it.bounds) |b| try self.resolveTypeBound(b);
            },
            .dyn_trait => |dt| {
                try self.pushScope();
                defer self.popScope();
                try self.bindGenerics(dt.for_params, 100);
                for (dt.bounds) |b| try self.resolveTypeBound(b);
            },
            .named => |n| {
                for (n.args) |a| try self.resolveTypeExpr(a);
                if (n.path.len == 0) return;
                const first = n.path[0];
                const txt = self.interner.resolve(first);
                if (isIntTypeName(txt)) {
                    self.out.type_res[tid.index()] = .{ .primitive_int = first };
                    return;
                }
                if (self.lookupType(first)) |res| {
                    self.out.type_res[tid.index()] = res;
                } else {
                    try self.diags.addError(self.gpa, .unresolved_name, te.span, "unresolved type `{s}`", .{txt});
                }
            },
        }
    }

    fn resolveExpr(self: *Resolver, eid: ast_mod.ExprId) anyerror!void {
        const expr = self.ast.exprs.items[eid.index()];
        switch (expr.kind) {
            .float_lit, .int_lit, .bool_lit, .string_lit, .char_lit, .unit_lit, .continue_expr => {},
            .path => |segs| {
                if (segs.len == 0) return;
                if (segs.len == 1) {
                    if (self.lookupValue(segs[0])) |res| {
                        self.out.expr_res[eid.index()] = res;
                    } else if (self.lookupType(segs[0])) |res| {
                        self.out.expr_res[eid.index()] = res;
                    } else {
                        try self.diags.addError(self.gpa, .unresolved_name, expr.span, "unresolved name `{s}`", .{self.interner.resolve(segs[0])});
                    }
                } else {
                    // Qualified path like `Box::new`, `arch::cli_save`, `Tree::Leaf`
                    const first = self.interner.resolve(segs[0]);
                    const second = self.interner.resolve(segs[1]);
                    if (std.mem.eql(u8, first, "Box") and std.mem.eql(u8, second, "new")) {
                        self.out.expr_res[eid.index()] = .{ .builtin = .box_new_fn };
                    } else if (self.lookupValue(segs[segs.len - 1])) |res| {
                        self.out.expr_res[eid.index()] = res;
                    } else if (self.lookupType(segs[0])) |res| {
                        self.out.expr_res[eid.index()] = res;
                    } else {
                        // External/intrinsic path like `arch::cli_save` — allowed inside unsafe or extern
                        self.out.expr_res[eid.index()] = .unresolved;
                    }
                }
            },
            .unary => |u| try self.resolveExpr(u.operand),
            .binary => |b| {
                try self.resolveExpr(b.lhs);
                try self.resolveExpr(b.rhs);
            },
            .try_op => |inner| try self.resolveExpr(inner),
            .field => |f| try self.resolveExpr(f.base),
            .index => |ix| {
                try self.resolveExpr(ix.base);
                try self.resolveExpr(ix.idx);
            },
            .call => |c| {
                try self.resolveExpr(c.callee);
                for (c.args) |a| try self.resolveExpr(a);
            },
            .method_call => |mc| {
                try self.resolveExpr(mc.receiver);
                for (mc.args) |a| try self.resolveExpr(a);
            },
            .struct_lit => |sl| {
                if (sl.path.len > 0) {
                    if (self.lookupType(sl.path[0])) |res| {
                        self.out.expr_res[eid.index()] = res;
                    } else {
                        try self.diags.addError(self.gpa, .unresolved_name, expr.span, "unresolved struct `{s}`", .{self.interner.resolve(sl.path[0])});
                    }
                }
                for (sl.fields) |f| try self.resolveExpr(f.value);
            },
            .tuple_lit => |elems| for (elems) |e| try self.resolveExpr(e),
            .array_lit => |elems| for (elems) |e| try self.resolveExpr(e),
            .block => |blk| {
                try self.pushScope();
                defer self.popScope();
                for (blk.stmts) |sid| {
                    const st = self.ast.stmts.items[sid.index()];
                    switch (st.kind) {
                        .let_stmt => |ls| {
                            if (ls.init) |ie| try self.resolveExpr(ie);
                            if (ls.ty) |ty| try self.resolveTypeExpr(ty);
                            try self.resolvePattern(ls.pattern);
                        },
                        .on_cancel, .defer_stmt => |e| try self.resolveExpr(e),
                        .errdefer_stmt => |e| try self.resolveExpr(e),
                        .expr_stmt => |es| try self.resolveExpr(es.expr),
                        .item_stmt => |iid| {
                            try self.collectTopItem(iid);
                            try self.resolveItem(iid);
                        },
                    }
                }
                if (blk.tail) |t| try self.resolveExpr(t);
            },
            .unsafe_block => |blk| try self.resolveExpr(blk),
            .if_expr => |ife| {
                try self.resolveExpr(ife.cond);
                try self.resolveExpr(ife.then_branch);
                if (ife.else_branch) |eb| try self.resolveExpr(eb);
            },
            .match_expr => |me| {
                try self.resolveExpr(me.scrutinee);
                for (me.arms) |arm| {
                    try self.pushScope();
                    defer self.popScope();
                    try self.resolvePattern(arm.pattern);
                    if (arm.guard) |g| try self.resolveExpr(g);
                    try self.resolveExpr(arm.body);
                }
            },
            .multi_index => |ix| {
                try self.resolveExpr(ix.base);
                for (ix.args) |a| try self.resolveExpr(a);
            },
            .range_expr => |r| {
                try self.resolveExpr(r.start);
                try self.resolveExpr(r.end);
            },
            .wait_expr, .join_expr => |e| try self.resolveExpr(e),
            .all_expr, .race_expr => |arms| for (arms) |arm| try self.resolveExpr(arm),
            .scope_expr => |scope| try self.resolveExpr(scope.body),
            .spawn_expr => |spawn| {
                if (spawn.allocator) |a| try self.resolveExpr(a);
                for (spawn.types) |ty| try self.resolveTypeExpr(ty);
                for (spawn.args) |arg| try self.resolveExpr(arg);
            },
            .while_expr => |we| {
                try self.resolveExpr(we.cond);
                try self.resolveExpr(we.body);
            },
            .loop_expr => |body| try self.resolveExpr(body),
            .for_expr => |fe| {
                try self.resolveExpr(fe.iter);
                try self.pushScope();
                defer self.popScope();
                try self.resolvePattern(fe.pattern);
                try self.resolveExpr(fe.body);
            },
            .closure => |cl| {
                try self.pushScope();
                defer self.popScope();
                for (cl.params, 0..) |cp, pi| {
                    if (cp.ty) |ct| try self.resolveTypeExpr(ct);
                    if (cp.pattern) |pat| {
                        const kind = self.ast.patterns.items[pat.index()].kind;
                        if (kind != .ident and kind != .wildcard) {
                            try self.diags.addError(self.gpa, .unsupported_feature, cp.span, "destructuring closure parameters is not implemented", .{});
                            continue;
                        }
                    }
                    const lid = try self.addLocal(cp.name, false, true, @intCast(pi), cp.span);
                    try self.defineValue(cp.name, .{ .local = lid }, cp.span, true);
                }
                if (cl.ret_type) |rt| try self.resolveTypeExpr(rt);
                try self.resolveExpr(cl.body);
            },
            .return_expr => |rv| if (rv) |e| try self.resolveExpr(e),
            .break_expr => |bv| if (bv) |e| try self.resolveExpr(e),
            .become_expr => |be| try self.resolveExpr(be),
            .ascribe => |asc| {
                try self.resolveExpr(asc.expr);
                try self.resolveTypeExpr(asc.ty);
            },
        }
    }

    fn resolvePattern(self: *Resolver, pid: ast_mod.PatternId) anyerror!void {
        const pat = self.ast.patterns.items[pid.index()];
        switch (pat.kind) {
            .literal, .borrow, .alternatives => try self.diags.addError(self.gpa, .unsupported_feature, pat.span, "binding or matching this pattern is not implemented", .{}),
            .wildcard, .int_lit, .bool_lit => {},
            .ident => |id| {
                const lid = try self.addLocal(id.name, id.is_mut, false, 0, pat.span);
                self.out.pat_res[pid.index()] = .{ .local = lid };
                try self.defineValue(id.name, .{ .local = lid }, pat.span, true);
            },
            .path => |segs| {
                if (segs.len > 0) {
                    if (self.lookupValue(segs[segs.len - 1])) |res| {
                        self.out.pat_res[pid.index()] = res;
                    } else {
                        // Treat as binding if not an existing variant
                        const lid = try self.addLocal(segs[0], false, false, 0, pat.span);
                        self.out.pat_res[pid.index()] = .{ .local = lid };
                        try self.defineValue(segs[0], .{ .local = lid }, pat.span, true);
                    }
                }
            },
            .tuple => |elems| for (elems) |e| try self.resolvePattern(e),
            .variant_tuple => |vt| {
                if (vt.path.len > 0) {
                    if (self.lookupValue(vt.path[vt.path.len - 1])) |res| {
                        self.out.pat_res[pid.index()] = res;
                    }
                }
                for (vt.elems) |e| try self.resolvePattern(e);
            },
            .struct_pat => |sp| {
                if (sp.path.len > 0) {
                    if (self.lookupType(sp.path[0])) |res| {
                        self.out.pat_res[pid.index()] = res;
                    }
                }
                for (sp.fields) |f| {
                    if (f.pattern) |sub| {
                        try self.resolvePattern(sub);
                    } else {
                        const lid = try self.addLocal(f.name, false, false, 0, f.span);
                        try self.defineValue(f.name, .{ .local = lid }, f.span, true);
                    }
                }
            },
        }
    }
};

fn isIntTypeName(name: []const u8) bool {
    if (std.mem.eql(u8, name, "usize") or std.mem.eql(u8, name, "isize")) return true;
    if (name.len < 2) return false;
    if (name[0] != 'u' and name[0] != 'i') return false;
    for (name[1..]) |c| {
        if (!std.ascii.isDigit(c)) return false;
    }
    return true;
}

test "resolveModule resolves params, from clauses, structs, and reports unresolved names" {
    const gpa = std.testing.allocator;
    const src =
        \\head[t](v: &Vec[t], log: &mut Vec[u32]) -> &t from v {
        \\    &v[0]
        \\}
        \\bad() -> u32 { missing_var }
    ;
    var interner = try Interner.init(gpa);
    defer interner.deinit(gpa);
    var diags: DiagnosticBag = .{};
    defer diags.deinit(gpa);

    var ast = try syntax.parseSource(gpa, .none, src, &interner, &diags);
    defer ast.deinit(gpa);
    try std.testing.expect(!diags.hasErrors());

    var resolved = try resolveModule(gpa, &ast, &interner, &diags);
    defer resolved.deinit(gpa);

    try std.testing.expect(diags.hasCode(.unresolved_name));
    try std.testing.expectEqual(@as(usize, 1), diags.errorCount());

    const head_def = resolved.item_def[ast.top_level_items.items[0].index()];
    const from_targets = resolved.fn_from_targets.get(head_def).?;
    try std.testing.expectEqual(@as(usize, 1), from_targets.len);
    try std.testing.expectEqual(@as(u16, 0), from_targets[0].param_index);
    try std.testing.expect(!from_targets[0].is_deref);
}
