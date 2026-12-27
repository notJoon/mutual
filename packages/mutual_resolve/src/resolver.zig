const std = @import("std");
const base = @import("mutual_base");
const syntax = @import("mutual_syntax");

const Span = base.Span;
const SymbolId = base.SymbolId;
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
    option_ty,
    result_ty,
    some_ctor,
    none_ctor,
    ok_ctor,
    err_ctor,
    ord_trait,
    eq_trait,
    copy_trait,
    discard_trait,
    escape_trait,
    fn_trait,
    fn_mut_trait,
    fn_once_trait,
    panic_fn,
    box_new_fn,
    unbox_fn,
    widen_fn,
    narrow_fn,
    wrap_fn,
    bytes_fn,
};

/// `trait_method_def`: a method declared in a trait; calls through a bound go to it until monomorphisation picks the instance's.
pub const DefKind = enum { fn_def, method_def, trait_method_def, struct_def, enum_def, variant_def, trait_def, impl_def, static_def, type_alias_def };
const SelfType = struct { target: ast_mod.TypeExprId, args: ?[]const Res = null };
pub const DefInfo = struct { self_type: ?*const SelfType = null, generic_owner: u32 = 0, id: DefId, kind: DefKind, name: SymbolId, span: Span, ast_item: ast_mod.ItemId = .none, parent_def: DefId = .none, sub_index: u32 = 0 };
pub const LocalInfo = struct { id: LocalId, owner_def: DefId, name: SymbolId, is_mut: bool, is_param: bool, param_index: u16 = 0, span: Span };

pub const Res = union(enum) {
    unresolved,
    self_type: *const SelfType,
    local: LocalId,
    def: DefId,
    /// `owner` identifies the generic parameter list that declared it; `index` is unique within one signature
    /// (instance and trait parameters come first, then the method's own).
    type_param: struct { owner: u32, index: u32, name: SymbolId, bounds: []const ast_mod.TypeBound = &.{} },
    primitive_int: SymbolId,
    primitive_bool,
    primitive_char,
    primitive_str,
    builtin: BuiltinKind,
};

pub const OriginTarget = struct { fields: []const SymbolId, is_deref: bool, is_disjoint: bool = false, param_index: u16 };

pub const ResolvedModule = struct {
    defs: std.ArrayList(DefInfo) = .empty,
    locals: std.ArrayList(LocalInfo) = .empty,
    expr_res: []Res = &.{},
    type_res: []Res = &.{},
    pat_res: []Res = &.{},
    item_def: []DefId = &.{},
    fn_from_targets: std.AutoHashMapUnmanaged(DefId, []const OriginTarget) = .empty,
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

pub fn resolveModule(gpa: std.mem.Allocator, ast: *const Ast, interner: *base.Interner, diags: *base.DiagnosticBag) !ResolvedModule {
    var out: ResolvedModule = .{ .arena = std.heap.ArenaAllocator.init(gpa) };
    errdefer out.deinit(gpa);
    out.expr_res = try gpa.alloc(Res, ast.exprs.items.len);
    @memset(out.expr_res, .unresolved);
    out.type_res = try gpa.alloc(Res, ast.types.items.len);
    @memset(out.type_res, .unresolved);
    out.pat_res = try gpa.alloc(Res, ast.patterns.items.len);
    @memset(out.pat_res, .unresolved);
    out.item_def = try gpa.alloc(DefId, ast.items.items.len);
    @memset(out.item_def, .none);

    var r = Resolver{ .gpa = gpa, .ast = ast, .interner = interner, .diags = diags, .out = &out };
    defer r.deinit();
    try r.pushScope();
    try r.registerBuiltins();
    // The module's items live in their own scope, so one named like a builtin shadows it.
    try r.pushScope();
    for (ast.top_level_items.items) |item_id| try r.collectTopItem(item_id);
    try r.collectImplItems();
    for (ast.top_level_items.items) |item_id| try r.resolveItem(item_id);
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
    interner: *base.Interner,
    diags: *base.DiagnosticBag,
    out: *ResolvedModule,
    scopes: std.ArrayList(Scope) = .empty,
    cur_fn_def: DefId = .none,
    cur_fn_locals: std.ArrayList(LocalId) = .empty,
    first_generic_owner: u32 = 0,
    next_generic_owner: u32 = 0,
    generic_base: u32 = 0,
    items: std.AutoHashMapUnmanaged(struct { owner: DefId, name: SymbolId }, DefId) = .empty,

    fn deinit(self: *Resolver) void {
        for (self.scopes.items) |*s| s.deinit(self.gpa);
        self.items.deinit(self.gpa);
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
    fn curScope(self: *Resolver) *Scope {
        return &self.scopes.items[self.scopes.items.len - 1];
    }

    fn addDef(self: *Resolver, info: DefInfo) !DefId {
        var copy = info;
        copy.id = @fromBackingInt(@intCast(@as(u32, @intCast(self.out.defs.items.len))));
        try self.out.defs.append(self.gpa, copy);
        return copy.id;
    }

    fn addLocal(self: *Resolver, name: SymbolId, is_mut: bool, is_param: bool, param_index: u16, span: Span) !LocalId {
        const id: LocalId = @fromBackingInt(@intCast(@as(u32, @intCast(self.out.locals.items.len))));
        try self.out.locals.append(self.gpa, .{ .id = id, .owner_def = self.cur_fn_def, .name = name, .is_mut = is_mut, .is_param = is_param, .param_index = param_index, .span = span });
        try self.cur_fn_locals.append(self.gpa, id);
        return id;
    }

    fn define(self: *Resolver, comptime ns: []const u8, name: SymbolId, res: Res, span: Span, shadow: bool) !void {
        const map = &@field(self.curScope(), ns);
        var duplicate = if (map.get(name)) |prev| !shadow or (res == .def and prev == .def) else false;
        if (res == .def) {
            // A struct and its constructor share one definition in both namespaces.
            const other = if (comptime std.mem.eql(u8, ns, "types")) &self.curScope().values else &self.curScope().types;
            if (other.get(name)) |prev| {
                if (prev == .def and prev.def != res.def) duplicate = true;
            }
        }
        if (duplicate) return self.diags.addError(self.gpa, .duplicate_definition, span, "duplicate definition `{s}`", .{self.interner.resolve(name)});
        try map.put(self.gpa, name, res);
    }

    fn lookup(self: *const Resolver, comptime ns: []const u8, name: SymbolId) ?Res {
        var i = self.scopes.items.len;
        while (i > 0) {
            i -= 1;
            if (@field(self.scopes.items[i], ns).get(name)) |r| {
                if (r == .type_param and r.type_param.owner < self.first_generic_owner) return null;
                return r;
            }
        }
        return null;
    }

    fn registerBuiltins(self: *Resolver) !void {
        for ([_]struct { []const u8, Res }{
            .{ "bool", .primitive_bool },                   .{ "char", .primitive_char },                  .{ "str", .primitive_str },
            .{ "Box", .{ .builtin = .box_ty } },            .{ "Option", .{ .builtin = .option_ty } },     .{ "Result", .{ .builtin = .result_ty } },
            .{ "Ord", .{ .builtin = .ord_trait } },         .{ "Eq", .{ .builtin = .eq_trait } },          .{ "Copy", .{ .builtin = .copy_trait } },
            .{ "Discard", .{ .builtin = .discard_trait } }, .{ "Escape", .{ .builtin = .escape_trait } },  .{ "Fn", .{ .builtin = .fn_trait } },
            .{ "FnMut", .{ .builtin = .fn_mut_trait } },    .{ "FnOnce", .{ .builtin = .fn_once_trait } },
        }) |e| try self.curScope().types.put(self.gpa, try self.interner.intern(self.gpa, e[0]), e[1]);
        for ([_]struct { []const u8, BuiltinKind }{
            .{ "Some", .some_ctor }, .{ "None", .none_ctor }, .{ "Ok", .ok_ctor },     .{ "Err", .err_ctor },
            .{ "box", .box_new_fn }, .{ "unbox", .unbox_fn }, .{ "widen", .widen_fn }, .{ "narrow", .narrow_fn },
            .{ "wrap", .wrap_fn },   .{ "bytes", .bytes_fn }, .{ "panic", .panic_fn },
        }) |e| try self.curScope().values.put(self.gpa, try self.interner.intern(self.gpa, e[0]), .{ .builtin = e[1] });
    }

    fn addItemDef(self: *Resolver, item_id: ast_mod.ItemId, kind: DefKind, name: SymbolId, span: Span) !DefId {
        const id = try self.addDef(.{ .id = .none, .kind = kind, .name = name, .span = span, .ast_item = item_id });
        self.out.item_def[item_id.index()] = id;
        return id;
    }

    fn collectTopItem(self: *Resolver, item_id: ast_mod.ItemId) !void {
        const item = self.ast.items.items[item_id.index()];
        switch (item.kind) {
            .fn_decl => |f| try self.define("values", f.name, .{ .def = try self.addItemDef(item_id, .fn_def, f.name, f.span) }, f.span, false),
            .static_decl => |st| try self.define("values", st.name, .{ .def = try self.addItemDef(item_id, .static_def, st.name, st.span) }, st.span, false),
            .trait_decl => |t| {
                const id = try self.addItemDef(item_id, .trait_def, t.name, t.span);
                try self.define("types", t.name, .{ .def = id }, t.span, false);
                for (t.methods, 0..) |m, mi| try self.define("values", m.name, .{ .def = try self.addDef(.{ .id = .none, .kind = .trait_method_def, .name = m.name, .span = m.span, .parent_def = id, .sub_index = @intCast(mi) }) }, m.span, false);
            },
            .type_alias => |ta| try self.define("types", ta.name, .{ .def = try self.addItemDef(item_id, .type_alias_def, ta.name, ta.span) }, ta.span, false),
            .struct_decl => |s| {
                const id = try self.addItemDef(item_id, .struct_def, s.name, s.span);
                try self.define("types", s.name, .{ .def = id }, s.span, false);
                try self.define("values", s.name, .{ .def = id }, s.span, true);
            },
            .enum_decl => |e| {
                const id = try self.addItemDef(item_id, .enum_def, e.name, e.span);
                try self.define("types", e.name, .{ .def = id }, e.span, false);
                for (e.variants, 0..) |v, vi| {
                    try self.define("values", v.name, .{ .def = try self.addDef(.{ .id = .none, .kind = .variant_def, .name = v.name, .span = v.span, .parent_def = id, .sub_index = @intCast(vi) }) }, v.span, true);
                }
            },
            .impl_decl => |im| {
                const id = try self.addItemDef(item_id, .impl_def, .empty, im.span);
                for (im.methods, 0..) |m, mi| _ = try self.addDef(.{ .id = .none, .kind = .method_def, .name = m.name, .span = m.span, .parent_def = id, .sub_index = @intCast(mi) });
            },
        }
    }

    fn ownerDef(self: *const Resolver, name: SymbolId) ?DefId {
        const res = self.lookup("types", name) orelse return null;
        const owner = if (res == .self_type) self.out.type_res[res.self_type.target.index()] else res;
        if (owner != .def) return null;
        return switch (self.out.getDef(owner.def).kind) {
            .struct_def, .enum_def => owner.def,
            else => null,
        };
    }

    fn collectImplItems(self: *Resolver) !void {
        var owners: std.AutoHashMapUnmanaged(DefId, DefId) = .empty;
        defer owners.deinit(self.gpa);
        for (self.out.defs.items) |d| {
            if (d.kind == .method_def) {
                // Collection emits each impl before its methods.
                const id = owners.get(d.parent_def) orelse continue;
                const entry = try self.items.getOrPut(self.gpa, .{ .owner = id, .name = d.name });
                if (entry.found_existing) try self.diags.addError(self.gpa, .duplicate_definition, d.span, "duplicate impl item `{s}`", .{self.interner.resolve(d.name)});
                entry.value_ptr.* = d.id;
                continue;
            }
            if (d.kind != .impl_def) continue;
            const im = self.ast.items.items[d.ast_item.index()].kind.impl_decl;
            if (im.trait_ref != null) continue;
            const ty = self.ast.types.items[im.target_type.index()].kind;
            const owner = if (ty == .named and ty.named.path.len == 1) self.ownerDef(ty.named.path[0]) else null;
            const id = owner orelse {
                try self.diags.addError(self.gpa, .type_mismatch, im.span, "impl requires a struct or enum declared in this file", .{});
                continue;
            };
            const decl = self.ast.items.items[self.out.getDef(id).ast_item.index()].kind;
            const arity = if (decl == .struct_decl) decl.struct_decl.generic_params.len else decl.enum_decl.generic_params.len;
            if (arity != ty.named.args.len or arity != im.generic_params.len) {
                try self.diags.addError(self.gpa, .type_mismatch, im.span, "impl requires one type variable per type argument", .{});
                continue;
            }
            for (im.generic_params) |gp| {
                var count: usize = 0;
                for (ty.named.args) |arg| {
                    const a = self.ast.types.items[arg.index()].kind;
                    if (a == .named and a.named.args.len == 0 and a.named.path.len == 1 and a.named.path[0] == gp.name) count += 1;
                }
                if (count != 1) try self.diags.addError(self.gpa, .type_mismatch, im.span, "impl arguments must be distinct type variables", .{});
            }
            try owners.put(self.gpa, d.id, id);
        }
    }

    // Resolve T.f before call checking so paths use ordinary argument and borrow rules.
    fn resolveAssociated(self: *Resolver, base_id: ast_mod.ExprId, dest: ast_mod.ExprId, name: SymbolId) !bool {
        const head = self.ast.exprs.items[base_id.index()].kind;
        if (head != .path or head.path.len != 1) return false;
        const owner = self.ownerDef(head.path[0]) orelse return false;
        if (self.items.get(.{ .owner = owner, .name = name })) |id| {
            self.out.expr_res[base_id.index()] = .{ .def = owner };
            self.out.expr_res[dest.index()] = .{ .def = id };
        } else try self.diags.addError(self.gpa, .unresolved_name, self.ast.exprs.items[dest.index()].span, "unknown associated function `{s}`", .{self.interner.resolve(name)});
        return true;
    }

    fn resolveItem(self: *Resolver, item_id: ast_mod.ItemId) !void {
        const item = self.ast.items.items[item_id.index()];
        const def_id = self.out.item_def[item_id.index()];
        switch (item.kind) {
            .fn_decl => |f| try self.resolveFnDecl(def_id, f, null),
            .static_decl => |st| {
                try self.resolveTypeExpr(st.ty);
                if (st.init) |ie| try self.resolveExpr(ie);
            },
            inline .struct_decl, .enum_decl, .trait_decl, .impl_decl, .type_alias => |decl, tag| {
                try self.pushScope();
                defer self.popScope();
                self.out.defs.items[def_id.index()].generic_owner = self.next_generic_owner;
                try self.bindGenerics(decl.generic_params, 0);
                const prev_base = self.generic_base;
                defer self.generic_base = prev_base;
                if (tag == .trait_decl or tag == .impl_decl) self.generic_base = @intCast(decl.generic_params.len);
                switch (tag) {
                    .struct_decl => for (decl.fields) |f| try self.resolveTypeExpr(f.ty),
                    .enum_decl => for (decl.variants) |v| {
                        try self.resolveTypeList(v.payload_types);
                        for (v.named_fields) |nf| try self.resolveTypeExpr(nf.ty);
                    },
                    .trait_decl => {
                        const def_count = self.out.defs.items.len;
                        for (0..def_count) |di| {
                            const d = self.out.defs.items[di];
                            if (d.kind == .trait_method_def and d.parent_def == def_id) try self.resolveFnDecl(d.id, decl.methods[d.sub_index], null);
                        }
                    },
                    .impl_decl => {
                        if (decl.trait_ref) |tr| try self.resolveTypeExpr(tr);
                        try self.resolveTypeExpr(decl.target_type);
                        var mi: usize = 0;
                        const def_count = self.out.defs.items.len;
                        for (0..def_count) |di| {
                            const d = self.out.defs.items[di];
                            if (d.kind == .method_def and d.parent_def == def_id) {
                                try self.resolveFnDecl(d.id, decl.methods[mi], decl);
                                mi += 1;
                            }
                        }
                    },
                    .type_alias => try self.resolveTypeExpr(decl.target),
                    else => unreachable,
                }
            },
        }
    }

    fn bindGenerics(self: *Resolver, params: []const ast_mod.GenericParam, index_base: u32) !void {
        const owner = self.next_generic_owner;
        self.next_generic_owner += 1;
        for (params, 0..) |gp, i| {
            const res = Res{ .type_param = .{ .owner = owner, .index = index_base + @as(u32, @intCast(i)), .name = gp.name, .bounds = gp.bounds } };
            try self.define("types", gp.name, res, gp.span, false);
        }
        for (params) |gp| for (gp.bounds) |b| try self.resolveTypeBound(b);
    }

    fn resolveTypeList(self: *Resolver, tids: []const ast_mod.TypeExprId) anyerror!void {
        for (tids) |t| try self.resolveTypeExpr(t);
    }
    fn resolveExprList(self: *Resolver, eids: []const ast_mod.ExprId) anyerror!void {
        for (eids) |e| try self.resolveExpr(e);
    }

    fn deferredName(self: *Resolver, name: []const u8, span: Span) !bool {
        for ([_][]const u8{ "Send", "Share", "IrqLock", "Mutex", "Atomic", "UnsafeCell", "Move", "Mmio", "Reg", "Vec", "Allocator" }) |feature| if (std.mem.eql(u8, feature, name)) {
            try self.diags.addError(self.gpa, .unsupported_feature, span, "deferred to v0.2: {s}", .{name});
            return true;
        };
        return false;
    }

    fn resolveTypeBound(self: *Resolver, b: ast_mod.TypeBound) !void {
        if (b.path.len > 1) try self.diags.addError(self.gpa, .unresolved_name, b.span, "unresolved bound path", .{});
        if (b.path.len == 1 and self.lookup("types", b.path[0]) == null) _ = try self.deferredName(self.interner.resolve(b.path[0]), b.span);
        try self.resolveTypeList(b.args);
        if (b.fn_params) |fps| try self.resolveTypeList(fps);
        if (b.fn_ret) |fr| try self.resolveTypeExpr(fr);
    }

    fn resolveFnDecl(self: *Resolver, def_id: DefId, f: ast_mod.FnDecl, impl: ?ast_mod.ImplDecl) !void {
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

        const first_owner = self.first_generic_owner;
        defer self.first_generic_owner = first_owner;
        if (prev_fn != .none) self.first_generic_owner = self.next_generic_owner;
        self.out.defs.items[def_id.index()].generic_owner = self.next_generic_owner;
        const inherent = impl != null and impl.?.trait_ref == null;
        const binding = if (impl) |im| blk: {
            const name = try self.interner.intern(self.gpa, "Self");
            const alias = try self.out.arena.allocator().create(SelfType);
            alias.* = .{ .target = im.target_type };
            self.out.defs.items[def_id.index()].self_type = alias;
            try self.define("types", name, .{ .self_type = alias }, f.span, false);
            const target = self.out.type_res[im.target_type.index()];
            if (self.ast.types.items[im.target_type.index()].kind == .named) try self.define("values", name, target, f.span, false);
            break :blk alias;
        } else null;
        try self.bindGenerics(f.generic_params, if (inherent) 0 else self.generic_base);
        if (inherent) {
            // Each method can strengthen the block parameters. Keep the target's argument order.
            const ty = self.ast.types.items[impl.?.target_type.index()].kind;
            if (ty == .named) {
                const args = try self.out.arena.allocator().alloc(Res, ty.named.args.len);
                for (ty.named.args, args) |arg, *res| {
                    const a = self.out.type_res[arg.index()];
                    res.* = if (a == .type_param) self.lookup("types", a.type_param.name) orelse .unresolved else a;
                }
                binding.?.args = args;
            }
        }
        for (f.self_bounds) |b| try self.resolveTypeBound(b);
        const outer_base = self.generic_base;
        self.generic_base = 0;
        defer self.generic_base = outer_base;
        for (f.params, 0..) |p, pi| {
            try self.resolveTypeExpr(p.ty);
            try self.define("values", p.name, .{ .local = try self.addLocal(p.name, p.is_mut, true, @intCast(pi), p.span) }, p.span, false);
        }
        if (f.ret_type) |rt| try self.resolveTypeExpr(rt);

        if (f.from_clause) |fc| {
            var targets: std.ArrayList(OriginTarget) = .empty;
            defer targets.deinit(self.gpa);
            for (fc) |oe| {
                for (f.params, 0..) |p, pi| if (p.name == oe.name) {
                    try targets.append(self.gpa, .{ .fields = oe.fields, .is_deref = oe.is_deref, .is_disjoint = oe.is_disjoint, .param_index = @intCast(pi) });
                    break;
                } else {} else try self.diags.addError(self.gpa, .unresolved_name, oe.span, "unknown parameter `{s}` in `from` clause", .{self.interner.resolve(oe.name)});
            }
            if (def_id != .none) try self.out.fn_from_targets.put(self.gpa, def_id, try self.out.arena.allocator().dupe(OriginTarget, targets.items));
        }
        if (f.body) |body| try self.resolveExpr(body);
        if (def_id != .none) try self.out.fn_locals.put(self.gpa, def_id, try self.out.arena.allocator().dupe(LocalId, self.cur_fn_locals.items));
    }

    fn resolveTypeExpr(self: *Resolver, tid: ast_mod.TypeExprId) anyerror!void {
        const te = self.ast.types.items[tid.index()];
        switch (te.kind) {
            .erased_fn => |bs| for (bs) |b| try self.resolveTypeBound(b),
            .int_arg => try self.diags.addError(self.gpa, .unsupported_feature, te.span, "integer type arguments are not implemented", .{}),
            .unit, .never => {},
            .ref_ty => |r| try self.resolveTypeExpr(r.inner),
            .raw_ptr => |p| try self.resolveTypeExpr(p.inner),
            .slice => |s| try self.resolveTypeExpr(s),
            .array => |a| {
                try self.resolveTypeExpr(a.elem);
                try self.resolveExpr(a.len);
            },
            .tuple => |es| try self.resolveTypeList(es),
            .fn_ptr => |fp| {
                try self.resolveTypeList(fp.params);
                if (fp.ret) |r| try self.resolveTypeExpr(r);
            },
            .impl_trait => |it| for (it.bounds) |b| try self.resolveTypeBound(b),
            .dyn_trait => |dt| for (dt.bounds) |b| try self.resolveTypeBound(b),
            .named => |n| {
                try self.resolveTypeList(n.args);
                if (n.path.len == 0) return;
                if (n.path.len > 1) return self.diags.addError(self.gpa, .unresolved_name, te.span, "unresolved type path", .{});
                const txt = self.interner.resolve(n.path[0]);
                if (isStandardIntTypeName(txt)) {
                    self.out.type_res[tid.index()] = .{ .primitive_int = n.path[0] };
                } else if (self.lookup("types", n.path[0])) |res| {
                    self.out.type_res[tid.index()] = res;
                } else if (std.mem.eql(u8, txt, "Self")) {
                    try self.diags.addError(self.gpa, .syntax_error, te.span, "reserved identifier", .{});
                } else if (!try self.deferredName(txt, te.span)) try self.diags.addError(self.gpa, .unresolved_name, te.span, "unresolved type `{s}`", .{txt});
            },
        }
    }

    fn variantPath(self: *const Resolver, path: []const SymbolId) ?Res {
        if (path.len == 1) return self.lookup("values", path[0]);
        if (path.len != 2) return null;
        const head = self.lookup("types", path[0]) orelse return null;
        const parent = if (head == .self_type) self.lookup("values", path[0]) orelse return null else head;
        if (parent == .def) for (self.out.defs.items) |d| {
            if (d.kind == .variant_def and d.parent_def == parent.def and d.name == path[1]) return .{ .def = d.id };
        };
        if (parent == .builtin) {
            const v = self.lookup("values", path[1]) orelse return null;
            if (v == .builtin) switch (v.builtin) {
                .some_ctor, .none_ctor => if (parent.builtin == .option_ty) return v,
                .ok_ctor, .err_ctor => if (parent.builtin == .result_ty) return v,
                else => {},
            };
        }
        return null;
    }

    fn resolveExpr(self: *Resolver, eid: ast_mod.ExprId) anyerror!void {
        const expr = self.ast.exprs.items[eid.index()];
        switch (expr.kind) {
            .float_lit, .int_lit, .bool_lit, .string_lit, .char_lit, .unit_lit, .continue_expr => {},
            .path => |segs| {
                if (segs.len == 0) return;
                if (std.mem.eql(u8, self.interner.resolve(segs[0]), "Self") and self.lookup("values", segs[0]) == null)
                    return self.diags.addError(self.gpa, .syntax_error, expr.span, "reserved identifier", .{});
                if (segs.len == 1) {
                    if (self.lookup("values", segs[0])) |res| {
                        if (res == .primitive_int)
                            return self.diags.addError(self.gpa, .unresolved_name, expr.span, "unresolved name `{s}`", .{self.interner.resolve(res.primitive_int)});
                        if (res == .local and self.cur_fn_def != .none and self.out.getLocal(res.local).owner_def != self.cur_fn_def)
                            try self.diags.addError(self.gpa, .closure_capture_error, expr.span, "nested `fn` cannot capture outer local `{s}`; use a closure instead", .{self.interner.resolve(segs[0])})
                        else
                            self.out.expr_res[eid.index()] = res;
                    } else if (self.lookup("types", segs[0])) |res| {
                        self.out.expr_res[eid.index()] = res;
                    } else try self.diags.addError(self.gpa, .unresolved_name, expr.span, "unresolved name `{s}`", .{self.interner.resolve(segs[0])});
                } else if (std.mem.eql(u8, self.interner.resolve(segs[0]), "Box") and std.mem.eql(u8, self.interner.resolve(segs[1]), "new")) {
                    self.out.expr_res[eid.index()] = .{ .builtin = .box_new_fn };
                } else if (self.variantPath(segs)) |res| {
                    self.out.expr_res[eid.index()] = res;
                } else try self.diags.addError(self.gpa, .unresolved_name, expr.span, "unresolved variant path", .{});
            },
            .unary => |u| try self.resolveExpr(u.operand),
            .binary => |b| {
                try self.resolveExpr(b.lhs);
                try self.resolveExpr(b.rhs);
            },
            .try_op, .unsafe_block, .loop_expr, .become_expr => |e| try self.resolveExpr(e),
            .field => |f| if (!try self.resolveAssociated(f.base, eid, f.name)) try self.resolveExpr(f.base),
            .index => |ix| {
                try self.resolveExpr(ix.base);
                try self.resolveExpr(ix.idx);
            },
            .multi_index => |ix| {
                try self.resolveExpr(ix.base);
                try self.resolveExprList(ix.args);
            },
            .range_expr => |r| {
                try self.resolveExpr(r.start);
                try self.resolveExpr(r.end);
            },
            .call => |c| {
                try self.resolveExpr(c.callee);
                try self.resolveTypeList(c.type_args);
                try self.resolveExprList(c.args);
            },
            .method_call => |mc| {
                if (!try self.resolveAssociated(mc.receiver, eid, mc.method)) try self.resolveExpr(mc.receiver);
                try self.resolveTypeList(mc.type_args);
                try self.resolveExprList(mc.args);
            },
            .tuple_lit, .array_lit => |es| try self.resolveExprList(es),
            .array_repeat => |ar| {
                try self.resolveExpr(ar.elem);
                try self.resolveExpr(ar.len);
            },
            .block => |blk| {
                try self.pushScope();
                defer self.popScope();
                for (blk.stmts) |sid| switch (self.ast.stmts.items[sid.index()].kind) {
                    .let_stmt => |ls| {
                        if (ls.init) |ie| try self.resolveExpr(ie);
                        if (ls.ty) |ty| try self.resolveTypeExpr(ty);
                        try self.resolvePattern(ls.pattern);
                    },
                    .expr_stmt => |es| try self.resolveExpr(es.expr),
                    .item_stmt => |iid| {
                        try self.collectTopItem(iid);
                        try self.resolveItem(iid);
                    },
                };
                if (blk.tail) |t| try self.resolveExpr(t);
            },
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
            .while_expr => |we| {
                try self.resolveExpr(we.cond);
                try self.resolveExpr(we.body);
            },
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
                for (cl.params) |cp| {
                    if (cp.ty) |ct| try self.resolveTypeExpr(ct);
                    try self.resolvePattern(cp.pattern);
                }
                if (cl.ret_type) |rt| try self.resolveTypeExpr(rt);
                try self.resolveExpr(cl.body);
            },
            .return_expr, .break_expr => |rv| if (rv) |e| try self.resolveExpr(e),
            .ascribe => |asc| {
                try self.resolveExpr(asc.expr);
                try self.resolveTypeExpr(asc.ty);
            },
        }
    }

    fn bindPatLocal(self: *Resolver, first: usize, pid: ?ast_mod.PatternId, name: SymbolId, is_mut: bool, span: Span) !void {
        if (self.curScope().values.get(name)) |prev| {
            if (prev == .local and prev.local.index() >= first)
                return self.diags.addError(self.gpa, .duplicate_definition, span, "duplicate pattern binding", .{});
        }
        const lid = try self.addLocal(name, is_mut, false, 0, span);
        if (pid) |p| self.out.pat_res[p.index()] = .{ .local = lid };
        try self.define("values", name, .{ .local = lid }, span, true);
    }

    fn resolvePattern(self: *Resolver, pid: ast_mod.PatternId) anyerror!void {
        try self.resolveSubpattern(self.out.locals.items.len, pid);
    }

    fn resolveSubpattern(self: *Resolver, first: usize, pid: ast_mod.PatternId) anyerror!void {
        const pat = self.ast.patterns.items[pid.index()];
        const path: []const SymbolId = switch (pat.kind) {
            .path => |p| p,
            .variant_tuple => |v| v.path,
            .struct_pat => |v| v.path,
            else => &.{},
        };
        if (path.len != 0 and std.mem.eql(u8, self.interner.resolve(path[0]), "Self") and self.lookup("values", path[0]) == null)
            return self.diags.addError(self.gpa, .syntax_error, pat.span, "reserved identifier", .{});
        switch (pat.kind) {
            .literal => |e| if (self.ast.exprs.items[e.index()].kind != .char_lit) try self.diags.addError(self.gpa, .unsupported_feature, pat.span, "binding or matching this pattern is not implemented", .{}),
            // Alternatives are top-level and binder-free (`A | B -> ...`); binders in them would need one local per name across all alternatives.
            .alternatives => |alts| for (alts) |a| {
                switch (self.ast.patterns.items[a.index()].kind) {
                    .path, .int_lit, .bool_lit, .wildcard, .literal => try self.resolveSubpattern(first, a),
                    else => try self.diags.addError(self.gpa, .unsupported_feature, self.ast.patterns.items[a.index()].span, "alternatives may only list payload-free variants and literals", .{}),
                }
            },
            .borrow => |b| try self.bindPatLocal(first, pid, b.name, false, pat.span),
            .wildcard, .int_lit, .bool_lit => {},
            .ident => |id| try self.bindPatLocal(first, pid, id.name, id.is_mut, pat.span),
            .path => |segs| if (segs.len > 0) {
                if (self.variantPath(segs)) |res| self.out.pat_res[pid.index()] = res else try self.diags.addError(self.gpa, .unresolved_name, pat.span, "unresolved pattern `{s}`", .{self.interner.resolve(segs[segs.len - 1])});
            },
            .tuple => |es| for (es) |e| try self.resolveSubpattern(first, e),
            .variant_tuple => |vt| {
                if (vt.path.len > 0) if (self.variantPath(vt.path)) |res| {
                    self.out.pat_res[pid.index()] = res;
                } else try self.diags.addError(self.gpa, .unresolved_name, pat.span, "unresolved constructor pattern", .{});
                for (vt.elems) |e| try self.resolveSubpattern(first, e);
            },
            .struct_pat => |sp| {
                if (sp.path.len > 0) if (self.variantPath(sp.path)) |res| {
                    self.out.pat_res[pid.index()] = res;
                };
                for (sp.fields) |f| if (f.pattern) |sub| try self.resolveSubpattern(first, sub) else try self.bindPatLocal(first, null, f.name, false, f.span);
            },
        }
    }
};

fn isStandardIntTypeName(name: []const u8) bool {
    return std.StaticStringMap(void).initComptime(.{
        .{ "u8", {} }, .{ "u16", {} }, .{ "u32", {} }, .{ "u64", {} }, .{ "usize", {} },
        .{ "i8", {} }, .{ "i16", {} }, .{ "i32", {} }, .{ "i64", {} }, .{ "isize", {} },
    }).has(name);
}

test "resolveModule resolves params, from clauses, local shadowing, and rejects non-standard ints" {
    const gpa = std.testing.allocator;
    const src =
        \\fn head<t>(v: &[t], log: &mut [u32]) -> &t from v { &v[0] }
        \\fn shadow_ok(x: u32) -> u32 { x = x + 1; x = x + 2; x }
        \\fn bad() -> u3 { missing_var }
    ;
    var interner = try base.Interner.init(gpa);
    defer interner.deinit(gpa);
    var diags: base.DiagnosticBag = .{};
    defer diags.deinit(gpa);
    var ast = try syntax.parseSource(gpa, .none, src, &interner, &diags);
    defer ast.deinit(gpa);
    try std.testing.expect(!diags.hasErrors());
    var resolved = try resolveModule(gpa, &ast, &interner, &diags);
    defer resolved.deinit(gpa);
    try std.testing.expect(diags.hasCode(.unresolved_name) and diags.errorCount() == 2);
    const ft = resolved.fn_from_targets.get(resolved.item_def[ast.top_level_items.items[0].index()]).?;
    try std.testing.expect(ft.len == 1 and ft[0].param_index == 0 and !ft[0].is_deref);
}
