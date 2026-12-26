const std = @import("std");
const base = @import("mutual_base");
const syntax = @import("mutual_syntax");
const types = @import("mutual_types");
const resolve = @import("mutual_resolve");
const unify_mod = @import("unify.zig");
const tir = @import("typed_ir.zig");

const Span = base.Span;
const SymbolId = base.SymbolId;
const Interner = base.Interner;
const DiagnosticBag = base.DiagnosticBag;
const Ast = syntax.Ast;
const ast_mod = syntax.ast;
const ResolvedModule = resolve.ResolvedModule;
const DefId = resolve.DefId;
const LocalId = resolve.LocalId;
const MonoTypeId = types.MonoTypeId;
const TypeDefId = types.TypeDefId;
const TraitDefId = types.TraitDefId;
const FnId = types.FnId;
const StaticId = types.StaticId;
const Unifier = unify_mod.Unifier;
const TypedModule = tir.TypedModule;

pub fn typecheckModule(
    gpa: std.mem.Allocator,
    ast: *const Ast,
    resolved: *const ResolvedModule,
    interner: *Interner,
    diags: *DiagnosticBag,
) !TypedModule {
    var out: TypedModule = .{
        .type_arena = try types.TypeArena.init(gpa),
        .arena = std.heap.ArenaAllocator.init(gpa),
    };
    errdefer out.deinit(gpa);

    out.expr_types = try gpa.alloc(MonoTypeId, ast.exprs.items.len);
    @memset(out.expr_types, .unit);
    out.local_types = try gpa.alloc(MonoTypeId, resolved.locals.items.len);
    @memset(out.local_types, .unit);

    var checker = Checker{
        .gpa = gpa,
        .ast = ast,
        .resolved = resolved,
        .interner = interner,
        .diags = diags,
        .out = &out,
        .unifier = Unifier.init(gpa, &out.type_arena),
    };
    defer checker.deinit();

    try checker.registerBuiltinTypeDefs();
    try checker.collectTypeDefsAndTraits();
    try checker.populateTypeDefBodies();
    try checker.collectStaticsAndFns();
    try checker.checkImplCoherence();
    try checker.checkAllStatics();
    try checker.checkAllFns();
    var it = out.call_type_args.iterator();
    while (it.next()) |entry| {
        const expr = ast.exprs.items[entry.key_ptr.index()];
        const fid: ?FnId = switch (expr.kind) {
            .call => |c| blk: {
                const res = resolved.expr_res[c.callee.index()];
                break :blk if (res == .def) out.def_to_fn.get(res.def) else null;
            },
            .method_call => out.method_targets.get(entry.key_ptr.*),
            else => null,
        };
        if (fid) |f_id| {
            const f = out.getFn(f_id);
            for (entry.value_ptr.*, f.generic_params) |*arg, param| {
                arg.* = try checker.unifier.resolveDeep(arg.*);
                const props = out.type_arena.propsOf(arg.*);
                if ((param.require_discard and !props.discard) or (param.require_escape and !props.escape))
                    try diags.addError(gpa, .trait_not_implemented, expr.span, "type argument violates its Discard or Escape bound", .{});
            }
        }
    }
    for (out.expr_types) |*ty| ty.* = try checker.unifier.resolveDeep(ty.*);
    for (out.local_types) |*ty| ty.* = try checker.unifier.resolveDeep(ty.*);

    return out;
}

const Checker = struct {
    gpa: std.mem.Allocator,
    ast: *const Ast,
    resolved: *const ResolvedModule,
    interner: *Interner,
    diags: *DiagnosticBag,
    out: *TypedModule,
    unifier: Unifier,
    next_trait_id: u32 = 10,
    reg_ro: TypeDefId = .none,
    reg_wo: TypeDefId = .none,
    reg_rw: TypeDefId = .none,
    in_unsafe: bool = false,
    cur_self_type: ?MonoTypeId = null,
    cur_fn_ret: MonoTypeId = .unit,
    cur_fn_def: DefId = .none,

    fn deinit(self: *Checker) void {
        self.unifier.deinit();
    }

    fn registerBuiltinTypeDefs(self: *Checker) !void {
        const specs = [_]struct { []const u8, types.BuiltinTypeKind, bool }{
            .{ "Box", .box_ty, true },
            .{ "Vec", .vec_ty, true },
            .{ "Option", .option_ty, false },
            .{ "Result", .result_ty, false },
            .{ "Reg", .reg_ty, false },
            .{ "Mmio", .mmio_ty, false },
            .{ "IrqLock", .irq_lock_ty, false },
            .{ "Mutex", .mutex_ty, false },
            .{ "Atomic", .atomic_ty, false },
        };
        inline for (.{ "RO", "WO", "RW" }, .{ "reg_ro", "reg_wo", "reg_rw" }) |name, field| {
            @field(self, field) = try self.out.type_arena.addTypeDef(self.gpa, .{
                .id = .none,
                .name = try self.interner.intern(self.gpa, name),
                .kind = .struct_def,
            });
        }
        for (specs) |s| {
            const sym = try self.interner.intern(self.gpa, s[0]);
            const id = try self.out.type_arena.addTypeDef(self.gpa, .{
                .id = .none,
                .name = sym,
                .kind = if (s[1] == .option_ty or s[1] == .result_ty) .enum_def else .struct_def,
                .has_drop = s[2],
                .builtin = s[1],
            });
            switch (s[1]) {
                .box_ty => self.out.builtin_box = id,
                .vec_ty => self.out.builtin_vec = id,
                .option_ty => self.out.builtin_option = id,
                .result_ty => self.out.builtin_result = id,
                .reg_ty => self.out.builtin_reg = id,
                .mmio_ty => self.out.builtin_mmio = id,
                .irq_lock_ty => self.out.builtin_irq_lock = id,
                .mutex_ty => self.out.builtin_mutex = id,
                .atomic_ty => self.out.builtin_atomic = id,
                .none => {},
            }
        }
    }

    fn collectTypeDefsAndTraits(self: *Checker) !void {
        for (self.resolved.defs.items) |d| {
            if (d.ast_item == .none) continue;
            const item = self.ast.items.items[d.ast_item.index()];
            switch (item.kind) {
                .struct_decl => |s| {
                    var derive_copy = s.is_copy;
                    for (s.attrs) |attr| {
                        if (std.mem.eql(u8, self.interner.resolve(attr.name), "derive")) {
                            if (attr.arg) |a| {
                                if (std.mem.eql(u8, self.interner.resolve(a), "Copy")) derive_copy = true;
                            }
                        }
                    }
                    const layout: types.StructLayout = if (s.is_extern) .@"extern" else .default;
                    const td_id = try self.out.type_arena.addTypeDef(self.gpa, .{
                        .id = .none,
                        .name = s.name,
                        .kind = .struct_def,
                        .is_pub = s.is_pub,
                        .is_view = s.is_view,
                        .is_linear = s.is_linear,
                        .is_pinned = s.is_pinned,
                        .derive_copy = derive_copy,
                        .layout = layout,
                    });
                    try self.out.def_to_typedef.put(self.gpa, d.id, td_id);
                },
                .enum_decl => |e| {
                    var derive_copy = e.is_copy;
                    for (e.attrs) |attr| {
                        if (std.mem.eql(u8, self.interner.resolve(attr.name), "derive")) {
                            if (attr.arg) |a| {
                                if (std.mem.eql(u8, self.interner.resolve(a), "Copy")) derive_copy = true;
                            }
                        }
                    }
                    const td_id = try self.out.type_arena.addTypeDef(self.gpa, .{
                        .id = .none,
                        .name = e.name,
                        .kind = .enum_def,
                        .is_pub = e.is_pub,
                        .is_view = e.is_view,
                        .is_linear = e.is_linear,
                        .is_pinned = e.is_pinned,
                        .derive_copy = derive_copy,
                    });
                    try self.out.def_to_typedef.put(self.gpa, d.id, td_id);
                },
                .trait_decl => {
                    const tid: TraitDefId = @fromBackingInt(@intCast(self.next_trait_id));
                    self.next_trait_id += 1;
                    try self.out.def_to_trait.put(self.gpa, d.id, tid);
                },
                else => {},
            }
        }
    }

    fn populateTypeDefBodies(self: *Checker) !void {
        for (self.resolved.defs.items) |d| {
            if (d.ast_item == .none) continue;
            const item = self.ast.items.items[d.ast_item.index()];
            switch (item.kind) {
                .struct_decl => |s| {
                    const td_id = self.out.def_to_typedef.get(d.id) orelse continue;
                    const gparams = try self.lowerGenericParams(s.generic_params);
                    var fields = try self.gpa.alloc(types.FieldDef, s.fields.len);
                    defer self.gpa.free(fields);
                    for (s.fields, 0..) |f, i| {
                        const fty = try self.lowerTypeExpr(f.ty);
                        fields[i] = .{ .is_pub = f.is_pub, .name = f.name, .ty = fty };
                        const fprops = self.out.type_arena.propsOf(fty);
                        if (!s.is_view and !fprops.escape) {
                            try self.diags.addError(
                                self.gpa,
                                .escape_violation,
                                f.span,
                                "field `{s}` has non-Escape view type; struct `{s}` must be declared `view type`",
                                .{ self.interner.resolve(f.name), self.interner.resolve(s.name) },
                            );
                        }
                        if (s.is_copy and !fprops.copy) {
                            try self.diags.addError(
                                self.gpa,
                                .trait_not_implemented,
                                f.span,
                                "`copy type` `{s}` cannot contain non-Copy field `{s}`",
                                .{ self.interner.resolve(s.name), self.interner.resolve(f.name) },
                            );
                        }
                        if (!s.is_linear and !fprops.discard) {
                            try self.diags.addError(
                                self.gpa,
                                .type_mismatch,
                                f.span,
                                "type `{s}` contains linear field `{s}` and must be declared `linear type`",
                                .{ self.interner.resolve(s.name), self.interner.resolve(f.name) },
                            );
                        }
                        if (!s.is_pinned and self.isPinnedType(fty)) {
                            try self.diags.addError(
                                self.gpa,
                                .type_mismatch,
                                f.span,
                                "type `{s}` contains pinned field `{s}` and must be declared `pinned type`",
                                .{ self.interner.resolve(s.name), self.interner.resolve(f.name) },
                            );
                        }
                    }
                    const td = self.out.type_arena.getTypeDefMut(td_id);
                    td.generic_params = gparams;
                    td.fields = try self.out.type_arena.dupeSlice(types.FieldDef, fields);
                },
                .enum_decl => |e| {
                    const td_id = self.out.def_to_typedef.get(d.id) orelse continue;
                    const gparams = try self.lowerGenericParams(e.generic_params);
                    var variants = try self.gpa.alloc(types.VariantDef, e.variants.len);
                    defer self.gpa.free(variants);
                    for (e.variants, 0..) |v, vi| {
                        var vfields: std.ArrayList(types.FieldDef) = .empty;
                        defer vfields.deinit(self.gpa);
                        for (v.payload_types) |pt| {
                            const fty = try self.lowerTypeExpr(pt);
                            try self.checkEnumPayloadModifiers(e, fty, v.span);
                            try vfields.append(self.gpa, .{ .is_pub = true, .name = .empty, .ty = fty });
                        }
                        for (v.named_fields) |nf| {
                            const fty = try self.lowerTypeExpr(nf.ty);
                            try self.checkEnumPayloadModifiers(e, fty, nf.span);
                            try vfields.append(self.gpa, .{ .is_pub = true, .name = nf.name, .ty = fty });
                        }
                        variants[vi] = .{
                            .name = v.name,
                            .fields = try self.out.type_arena.dupeSlice(types.FieldDef, vfields.items),
                        };
                    }
                    const td = self.out.type_arena.getTypeDefMut(td_id);
                    td.generic_params = gparams;
                    td.variants = try self.out.type_arena.dupeSlice(types.VariantDef, variants);
                },
                else => {},
            }
        }
    }

    fn collectStaticsAndFns(self: *Checker) !void {
        for (self.resolved.defs.items) |d| {
            if (d.kind != .static_def or d.ast_item == .none) continue;
            const st = self.ast.items.items[d.ast_item.index()].kind.static_decl;
            const ty = try self.lowerTypeExpr(st.ty);
            const sid: StaticId = @fromBackingInt(@intCast(@as(u32, @intCast(self.out.statics.items.len))));
            try self.out.statics.append(self.gpa, .{
                .id = sid,
                .def_id = d.id,
                .name = st.name,
                .span = st.span,
                .is_pub = st.is_pub,
                .ty = ty,
                .init = st.init,
            });
            try self.out.def_to_static.put(self.gpa, d.id, sid);
        }

        for (self.resolved.defs.items) |d| {
            if (d.kind == .fn_def and d.ast_item != .none) {
                const f = self.ast.items.items[d.ast_item.index()].kind.fn_decl;
                try self.registerFn(d.id, f, false, .none);
            } else if (d.kind == .method_def and d.parent_def != .none) {
                const parent_info = self.resolved.getDef(d.parent_def);
                const im = self.ast.items.items[parent_info.ast_item.index()].kind.impl_decl;
                const prev_self = self.cur_self_type;
                const target_mono = try self.lowerTypeExpr(im.target_type);
                self.cur_self_type = target_mono;
                defer self.cur_self_type = prev_self;

                const owner_td: TypeDefId = switch (self.out.type_arena.getMono(target_mono)) {
                    .named => |n| n.def,
                    else => .none,
                };
                try self.registerFn(d.id, im.methods[d.sub_index], true, owner_td);
            }
        }
    }

    fn registerFn(self: *Checker, def_id: DefId, f: ast_mod.FnDecl, is_method: bool, owner_td: TypeDefId) !void {
        const gparams = try self.lowerGenericParams(f.generic_params);

        var param_monos = try self.gpa.alloc(MonoTypeId, f.params.len);
        defer self.gpa.free(param_monos);

        for (f.params, 0..) |p, i| {
            param_monos[i] = try self.lowerTypeExpr(p.ty);
        }

        const ret_ty = if (f.ret_type) |rt| try self.lowerTypeExpr(rt) else MonoTypeId.unit;

        var param_locals: std.ArrayList(LocalId) = .empty;
        defer param_locals.deinit(self.gpa);
        if (self.resolved.fn_locals.get(def_id)) |locals| {
            for (locals) |lid| {
                const linfo = self.resolved.getLocal(lid);
                if (linfo.is_param and linfo.param_index < param_monos.len) {
                    self.out.local_types[lid.index()] = param_monos[linfo.param_index];
                    try param_locals.append(self.gpa, lid);
                }
            }
        }

        // Declared bounds: `from` clause
        var bounds: types.DeclaredBounds = .{};
        if (self.resolved.fn_from_targets.get(def_id)) |targets| {
            bounds.has_from_clause = true;
            const slots = try self.out.arena.allocator().alloc(types.RetOrigin, targets.len);
            const arena = &self.out.type_arena;
            for (targets, slots) |t, *entry| {
                if (t.is_disjoint and !f.is_extern and !f.is_unsafe and (f.body == null or !self.exprContainsUnsafe(f.body.?))) {
                    try self.diags.addError(self.gpa, .unsafe_required, f.span, "`from disjoint` requires an `extern fn` or `unsafe` block", .{});
                }
                const pty_mono = arena.getMono(param_monos[t.param_index]);
                const inner_is_view = pty_mono == .ref_ty and arena.isViewKind(pty_mono.ref_ty.inner);
                var slot: types.OriginSlot = if (t.is_deref and t.fields.len == 0 and inner_is_view)
                    .{ .content = t.param_index }
                else if (t.is_deref)
                    types.OriginSlot.pointee(t.param_index, &.{})
                else
                    .{ .param = t.param_index };
                if (t.fields.len > 0) {
                    const fields = try self.out.arena.allocator().alloc(u16, t.fields.len);
                    var cur_ty = self.stripRefAndMmio(param_monos[t.param_index]);
                    var ty = arena.getMono(cur_ty);
                    if (pty_mono != .ref_ty and !arena.isViewKind(param_monos[t.param_index])) {
                        try self.diags.addError(self.gpa, .type_mismatch, f.span, "field origin requires a view parameter", .{});
                        entry.* = .{ .slot = slot, .disjoint = t.is_disjoint };
                        continue;
                    }
                    for (t.fields, fields) |name, *idx| {
                        const td_opt: ?*const types.TypeDef = if (ty == .named) arena.getTypeDef(ty.named.def) else null;
                        const members: []const types.FieldDef = if (td_opt) |td| td.fields else &.{};
                        for (members, 0..) |field, j| {
                            if (field.name != name) continue;
                            if (f.is_pub and (td_opt == null or !td_opt.?.is_pub or !field.is_pub)) {
                                try self.diags.addError(
                                    self.gpa,
                                    .private_field_in_from,
                                    f.span,
                                    "`pub fn` cannot expose private field `{s}` in `from` clause",
                                    .{self.interner.resolve(name)},
                                );
                            }
                            idx.* = @intCast(j);
                            cur_ty = self.stripRefAndMmio(field.ty);
                            ty = arena.getMono(cur_ty);
                            break;
                        } else {
                            try self.diags.addError(self.gpa, .unresolved_name, f.span, "unknown field `{s}` in from clause", .{self.interner.resolve(name)});
                            break;
                        }
                    } else slot = types.OriginSlot.pointee(t.param_index, fields);
                }
                entry.* = .{ .slot = slot, .disjoint = t.is_disjoint };
            }
            bounds.from_slots = slots;
        }

        const fn_id: FnId = @fromBackingInt(@intCast(@as(u32, @intCast(self.out.fns.items.len))));
        try self.out.fns.append(self.gpa, .{
            .id = fn_id,
            .def_id = def_id,
            .name = f.name,
            .span = f.span,
            .is_pub = f.is_pub,
            .is_unsafe = f.is_unsafe,
            .is_extern = f.is_extern,
            .is_method = is_method,
            .owner_type = owner_td,
            .generic_params = gparams,
            .param_locals = try self.out.arena.allocator().dupe(LocalId, param_locals.items),
            .param_types = try self.out.arena.allocator().dupe(MonoTypeId, param_monos),
            .ret_type = ret_ty,
            .declared_bounds = bounds,
            .body = f.body,
        });
        try self.out.def_to_fn.put(self.gpa, def_id, fn_id);
    }

    fn isPinnedType(self: *const Checker, id: MonoTypeId) bool {
        return switch (self.out.type_arena.getMono(self.unifier.resolveMono(id))) {
            .named => |n| blk: {
                const td = self.out.type_arena.getTypeDef(n.def);
                if (td.is_pinned or td.builtin == .reg_ty) break :blk true;
                break :blk false;
            },
            else => false,
        };
    }

    fn checkEnumPayloadModifiers(self: *Checker, e: ast_mod.EnumDecl, fty: MonoTypeId, span: Span) !void {
        const fprops = self.out.type_arena.propsOf(fty);
        if (!e.is_view and !fprops.escape) {
            try self.diags.addError(self.gpa, .escape_violation, span, "enum `{s}` variant has non-Escape view payload; declare `view type`", .{self.interner.resolve(e.name)});
        }
        if (e.is_copy and !fprops.copy) {
            try self.diags.addError(self.gpa, .trait_not_implemented, span, "`copy type` `{s}` cannot have non-Copy variant payload", .{self.interner.resolve(e.name)});
        }
        if (!e.is_linear and !fprops.discard) {
            try self.diags.addError(self.gpa, .type_mismatch, span, "enum `{s}` has linear payload and must be declared `linear type`", .{self.interner.resolve(e.name)});
        }
        if (!e.is_pinned and self.isPinnedType(fty)) {
            try self.diags.addError(self.gpa, .type_mismatch, span, "enum `{s}` has pinned payload and must be declared `pinned type`", .{self.interner.resolve(e.name)});
        }
    }

    fn exprContainsUnsafe(self: *const Checker, eid: ast_mod.ExprId) bool {
        const expr = self.ast.exprs.items[eid.index()];
        return switch (expr.kind) {
            .unsafe_block => true,
            .block => |b| blk: {
                for (b.stmts) |sid| {
                    switch (self.ast.stmts.items[sid.index()].kind) {
                        .let_stmt => |ls| if (ls.init) |ie| if (self.exprContainsUnsafe(ie)) break :blk true,
                        .expr_stmt => |es| if (self.exprContainsUnsafe(es.expr)) break :blk true,
                        .item_stmt => {},
                    }
                }
                break :blk if (b.tail) |t| self.exprContainsUnsafe(t) else false;
            },
            .if_expr => |ife| self.exprContainsUnsafe(ife.cond) or self.exprContainsUnsafe(ife.then_branch) or (if (ife.else_branch) |eb| self.exprContainsUnsafe(eb) else false),
            .match_expr => |me| blk: {
                if (self.exprContainsUnsafe(me.scrutinee)) break :blk true;
                for (me.arms) |arm| {
                    if (arm.guard) |g| if (self.exprContainsUnsafe(g)) break :blk true;
                    if (self.exprContainsUnsafe(arm.body)) break :blk true;
                }
                break :blk false;
            },
            .while_expr => |we| self.exprContainsUnsafe(we.cond) or self.exprContainsUnsafe(we.body),
            .loop_expr => |body| self.exprContainsUnsafe(body),
            .for_expr => |fe| self.exprContainsUnsafe(fe.iter) or self.exprContainsUnsafe(fe.body),
            .binary => |b| self.exprContainsUnsafe(b.lhs) or self.exprContainsUnsafe(b.rhs),
            .unary => |u| self.exprContainsUnsafe(u.operand),
            .try_op => |inner| self.exprContainsUnsafe(inner),
            .field => |fld| self.exprContainsUnsafe(fld.base),
            .index => |ix| self.exprContainsUnsafe(ix.base) or self.exprContainsUnsafe(ix.idx),
            .call => |c| blk: {
                if (self.exprContainsUnsafe(c.callee)) break :blk true;
                for (c.args) |a| if (self.exprContainsUnsafe(a)) break :blk true;
                break :blk false;
            },
            .method_call => |mc| blk: {
                if (self.exprContainsUnsafe(mc.receiver)) break :blk true;
                for (mc.args) |a| if (self.exprContainsUnsafe(a)) break :blk true;
                break :blk false;
            },
            .struct_lit => |sl| blk: {
                for (sl.fields) |fld| if (self.exprContainsUnsafe(fld.value)) break :blk true;
                break :blk false;
            },
            .tuple_lit, .array_lit => |es| blk: {
                for (es) |e| if (self.exprContainsUnsafe(e)) break :blk true;
                break :blk false;
            },
            .closure => |cl| self.exprContainsUnsafe(cl.body),
            .return_expr, .break_expr => |rv| if (rv) |e| self.exprContainsUnsafe(e) else false,
            .become_expr => |be| self.exprContainsUnsafe(be),
            .ascribe => |asc| self.exprContainsUnsafe(asc.expr),
            else => false,
        };
    }

    fn checkImplCoherence(self: *Checker) !void {
        for (self.resolved.defs.items) |d| {
            if (d.kind != .impl_def or d.ast_item == .none) continue;
            const im = self.ast.items.items[d.ast_item.index()].kind.impl_decl;
            const trait_ref = im.trait_ref orelse continue;

            const trait_id: TraitDefId = switch (self.resolved.type_res[trait_ref.index()]) {
                .def => |td| self.out.def_to_trait.get(td) orelse .none,
                .builtin => |bk| @fromBackingInt(@intCast(@as(u32, @backingInt(bk)))),
                else => .none,
            };
            const target_mono = try self.lowerTypeExpr(im.target_type);
            const target_def: TypeDefId = switch (self.out.type_arena.getMono(target_mono)) {
                .named => |n| n.def,
                else => .none,
            };
            if (trait_id == .none or target_def == .none) continue;

            for (self.out.trait_impls.items) |existing| {
                if (existing.trait_id == trait_id and existing.target_def == target_def) {
                    try self.diags.addError(self.gpa, .overlapping_impl, im.span, "conflicting trait implementation for same type", .{});
                    break;
                }
            }
            try self.out.trait_impls.append(self.gpa, .{
                .trait_id = trait_id,
                .target_def = target_def,
                .span = im.span,
            });
        }
    }

    fn checkAllStatics(self: *Checker) !void {
        for (self.out.statics.items) |st| {
            const props = self.out.type_arena.propsOf(st.ty);
            if (!props.escape) {
                try self.diags.addError(
                    self.gpa,
                    .escape_violation,
                    st.span,
                    "static `{s}` cannot store non-Escape view type",
                    .{self.interner.resolve(st.name)},
                );
            }
            if (!props.share) {
                try self.diags.addError(
                    self.gpa,
                    .static_not_share,
                    st.span,
                    "immutable `static {s}` type does not satisfy `Share`",
                    .{self.interner.resolve(st.name)},
                );
            }
            if (st.init) |ie| {
                try self.checkMono(ie, st.ty);
            }
        }
    }

    fn checkAllFns(self: *Checker) !void {
        for (self.out.fns.items) |fn_info| {
            const body = fn_info.body orelse continue;
            self.cur_fn_ret = fn_info.ret_type;
            self.cur_fn_def = fn_info.def_id;
            self.in_unsafe = fn_info.is_unsafe;
            try self.checkMono(body, fn_info.ret_type);
        }
        var negative = try std.DynamicBitSetUnmanaged.initEmpty(self.gpa, self.ast.exprs.items.len);
        defer negative.deinit(self.gpa);
        for (self.ast.exprs.items) |expr| {
            if (expr.kind == .unary and expr.kind.unary.op == .neg) negative.set(expr.kind.unary.operand.index());
        }
        for (self.ast.exprs.items, self.out.expr_types, 0..) |expr, ty, i| {
            if (expr.kind != .int_lit) continue;
            const mt = self.out.type_arena.getMono(ty);
            if (mt == .int_ty and !literalFits(expr.kind.int_lit, mt.int_ty, negative.isSet(i)))
                try self.diags.addError(self.gpa, .type_mismatch, expr.span, "integer literal exceeds its type", .{});
        }
    }

    fn literalFits(n: u64, ty: types.IntType, negated: bool) bool {
        const bits = ty.bits - @as(u16, @intFromBool(ty.signed));
        if (bits >= 64) return true;
        const limit = @as(u64, 1) << @intCast(bits);
        return n < limit or (negated and ty.signed and n == limit);
    }

    fn lowerGenericParams(self: *Checker, params: []const ast_mod.GenericParam) ![]const types.GenericParamDef {
        if (params.len == 0) return &.{};
        var out_list = try self.gpa.alloc(types.GenericParamDef, params.len);
        defer self.gpa.free(out_list);
        for (params, 0..) |gp, i| {
            var req_discard = true;
            var req_escape = true;
            var callable_bound: ?types.CallableBound = null;
            for (gp.bounds) |b| {
                if (b.path.len == 0) continue;
                const bname = self.interner.resolve(b.path[0]);
                if (b.relaxed and std.mem.eql(u8, bname, "Discard")) req_discard = false;
                if (b.relaxed and std.mem.eql(u8, bname, "Escape")) req_escape = false;
                if (b.fn_params) |fps| {
                    const kind: types.FnTraitKind = if (std.mem.eql(u8, bname, "FnMut")) .fn_mut else if (std.mem.eql(u8, bname, "FnOnce")) .fn_once else .fn_shared;
                    var pl = try self.gpa.alloc(MonoTypeId, fps.len);
                    defer self.gpa.free(pl);
                    for (fps, 0..) |fp, fi| pl[fi] = try self.lowerTypeExpr(fp);
                    const ret = if (b.fn_ret) |fr| try self.lowerTypeExpr(fr) else MonoTypeId.unit;
                    callable_bound = .{
                        .kind = kind,
                        .params = try self.out.type_arena.dupeSlice(MonoTypeId, pl),
                        .ret = ret,
                    };
                }
            }
            out_list[i] = .{
                .name = gp.name,
                .require_discard = req_discard,
                .require_escape = req_escape,
                .callable_bound = callable_bound,
            };
        }
        return try self.out.type_arena.dupeSlice(types.GenericParamDef, out_list);
    }

    fn lowerCallableBoundsMono(self: *Checker, bounds: []const ast_mod.TypeBound, callable: types.CallableKind) anyerror!MonoTypeId {
        for (bounds) |b| {
            if (b.path.len == 0) continue;
            if (b.fn_params) |fps| {
                const name = self.interner.resolve(b.path[0]);
                const kind: types.FnTraitKind = if (std.mem.eql(u8, name, "FnMut")) .fn_mut else if (std.mem.eql(u8, name, "FnOnce")) .fn_once else .fn_shared;
                var pl = try self.gpa.alloc(MonoTypeId, fps.len);
                defer self.gpa.free(pl);
                for (fps, 0..) |fp, i| pl[i] = try self.lowerTypeExpr(fp);
                const ret = if (b.fn_ret) |fr| try self.lowerTypeExpr(fr) else MonoTypeId.unit;
                return try self.out.type_arena.addMono(self.gpa, .{ .fn_mono = .{
                    .kind = kind,
                    .callable = callable,
                    .params = try self.out.type_arena.dupeSlice(MonoTypeId, pl),
                    .ret = ret,
                } });
            }
        }
        return try self.unifier.freshVar();
    }

    fn lowerTypeExpr(self: *Checker, tid: ast_mod.TypeExprId) anyerror!MonoTypeId {
        const te = self.ast.types.items[tid.index()];
        return switch (te.kind) {
            .unit => .unit,
            .erased_fn => |bounds| try self.lowerCallableBoundsMono(bounds, .fn_ptr),
            .int_arg => .err_ty,
            .never => .never,
            .ref_ty => |r| blk: {
                const rk: types.RefKind = switch (r.kind) {
                    .shared => .shared,
                    .exclusive => .exclusive,
                    .out => .out,
                };
                const inner = try self.lowerTypeExpr(r.inner);
                break :blk try self.out.type_arena.addMono(self.gpa, .{ .ref_ty = .{ .kind = rk, .inner = inner } });
            },
            .raw_ptr => |p| try self.out.type_arena.addMono(self.gpa, .{ .raw_ptr = .{
                .is_mut = p.is_mut,
                .inner = try self.lowerTypeExpr(p.inner),
            } }),
            .slice => |s| try self.out.type_arena.addMono(self.gpa, .{ .slice = try self.lowerTypeExpr(s) }),
            .array => |a| blk: {
                const elem = try self.lowerTypeExpr(a.elem);
                const len: u64 = switch (self.ast.exprs.items[a.len.index()].kind) {
                    .int_lit => |v| v,
                    else => 0,
                };
                break :blk try self.out.type_arena.addMono(self.gpa, .{ .array = .{ .elem = elem, .len = len } });
            },
            .tuple => |elems| blk: {
                var list = try self.gpa.alloc(MonoTypeId, elems.len);
                defer self.gpa.free(list);
                for (elems, 0..) |e, i| list[i] = try self.lowerTypeExpr(e);
                break :blk try self.out.type_arena.addMono(self.gpa, .{ .tuple = try self.out.type_arena.dupeSlice(MonoTypeId, list) });
            },
            .fn_ptr => |fp| blk: {
                var plist = try self.gpa.alloc(MonoTypeId, fp.params.len);
                defer self.gpa.free(plist);
                for (fp.params, 0..) |p, i| plist[i] = try self.lowerTypeExpr(p);
                const ret = if (fp.ret) |r| try self.lowerTypeExpr(r) else MonoTypeId.unit;
                break :blk try self.out.type_arena.addMono(self.gpa, .{ .fn_mono = .{
                    .kind = .fn_shared,
                    .callable = .fn_ptr,
                    .params = try self.out.type_arena.dupeSlice(MonoTypeId, plist),
                    .ret = ret,
                } });
            },
            .impl_trait => |it| try self.lowerCallableBoundsMono(it.bounds, .impl_fn),
            .dyn_trait => |dt| try self.lowerCallableBoundsMono(dt.bounds, .dyn_fn),
            .named => |n| blk: {
                var args = try self.gpa.alloc(MonoTypeId, n.args.len);
                defer self.gpa.free(args);
                for (n.args, 0..) |a, i| args[i] = try self.lowerTypeExpr(a);
                const args_dup = try self.out.type_arena.dupeSlice(MonoTypeId, args);

                const res = self.resolved.type_res[tid.index()];
                break :blk switch (res) {
                    .primitive_bool => .bool_ty,
                    .primitive_char => .char_ty,
                    .primitive_str => .str_ty,
                    .primitive_int => |sym| blk2: {
                        const it = types.IntType.parseName(self.interner.resolve(sym)) orelse break :blk2 .err_ty;
                        break :blk2 try self.out.type_arena.addMono(self.gpa, .{ .int_ty = it });
                    },
                    .self_type => self.cur_self_type orelse .err_ty,
                    .type_param => |tp| try self.out.type_arena.addMono(self.gpa, .{ .type_param = .{ .index = tp.index, .name = tp.name, .allow_linear = tp.allow_linear, .allow_non_escape = tp.allow_non_escape } }),
                    .def => |did| blk2: {
                        if (self.out.def_to_typedef.get(did)) |td_id| {
                            break :blk2 try self.out.type_arena.addMono(self.gpa, .{ .named = .{ .def = td_id, .args = args_dup } });
                        }
                        break :blk2 .err_ty;
                    },
                    .builtin => |bk| blk2: {
                        const td_opt: ?TypeDefId = switch (bk) {
                            .ro_tag => self.reg_ro,
                            .wo_tag => self.reg_wo,
                            .rw_tag => self.reg_rw,
                            .box_ty => self.out.builtin_box,
                            .vec_ty => self.out.builtin_vec,
                            .option_ty => self.out.builtin_option,
                            .result_ty => self.out.builtin_result,
                            .reg_ty => self.out.builtin_reg,
                            .mmio_ty => self.out.builtin_mmio,
                            .irq_lock_ty => self.out.builtin_irq_lock,
                            .mutex_ty => self.out.builtin_mutex,
                            .atomic_ty => self.out.builtin_atomic,
                            else => null,
                        };
                        if (td_opt) |td_id| {
                            break :blk2 try self.out.type_arena.addMono(self.gpa, .{ .named = .{ .def = td_id, .args = args_dup } });
                        }
                        break :blk2 .unit;
                    },
                    else => .err_ty,
                };
            },
        };
    }

    // -------------------------------------------------------------------------
    // Rank-1 Bidirectional Type Checking
    // -------------------------------------------------------------------------

    fn checkMono(self: *Checker, eid: ast_mod.ExprId, expected_in: MonoTypeId) anyerror!void {
        const expr = self.ast.exprs.items[eid.index()];
        const expected = self.unifier.resolveMono(expected_in);
        const exp_ty = self.out.type_arena.getMono(expected);

        if (exp_ty == .int_ty) self.contextualizeLiterals(eid, expected);

        // Checking-mode rule for closures
        if (expr.kind == .closure and exp_ty == .fn_mono) {
            const cl = expr.kind.closure;
            const fn_m = exp_ty.fn_mono;
            const param_count = @min(cl.params.len, fn_m.params.len);
            var pmonos = try self.gpa.alloc(MonoTypeId, cl.params.len);
            defer self.gpa.free(pmonos);

            for (cl.params, 0..) |cp, i| {
                const pty: MonoTypeId = if (cp.ty) |ct|
                    try self.lowerTypeExpr(ct)
                else if (i < param_count)
                    fn_m.params[i]
                else
                    try self.unifier.freshVar();
                pmonos[i] = pty;
                if (self.resolved.fn_locals.get(self.cur_fn_def)) |locals| {
                    for (locals) |lid| {
                        const li = self.resolved.getLocal(lid);
                        if (li.name == cp.name and li.span.start == cp.span.start) {
                            self.out.local_types[lid.index()] = pty;
                        }
                    }
                }
            }
            try self.checkMono(cl.body, fn_m.ret);
            const cl_mono = try self.analyzeClosure(eid, cl, pmonos, self.out.expr_types[cl.body.index()]);
            self.unifier.unifyMono(cl_mono, expected) catch {
                try self.diags.addError(self.gpa, .closure_capture_error, expr.span, "closure capture mode does not satisfy expected function type", .{});
            };
            return;
        }

        if (expr.kind == .int_lit and exp_ty == .int_ty) {
            self.out.expr_types[eid.index()] = expected;
            return;
        }

        const actual = try self.inferMono(eid);
        if (actual == .err_ty or expected == .err_ty or actual == .never) return;

        // Implicit shared reborrow / shared borrow when declared expected type has outer `&T`.
        // Recorded in `out.implicit_borrows` so NIR lowering emits an explicit borrow/reborrow!
        if (exp_ty == .ref_ty and exp_ty.ref_ty.kind == .shared) {
            const act_ty = self.out.type_arena.getMono(actual);
            if (act_ty == .ref_ty and act_ty.ref_ty.kind == .exclusive) {
                self.unifier.unifyMono(act_ty.ref_ty.inner, exp_ty.ref_ty.inner) catch {
                    try self.diags.addError(self.gpa, .type_mismatch, expr.span, "type mismatch in expression", .{});
                    return;
                };
                try self.out.implicit_borrows.put(self.gpa, eid, expected);
                return;
            }
            if (act_ty != .ref_ty) {
                if (self.unifier.unifyMono(actual, exp_ty.ref_ty.inner)) |_| {
                    try self.out.implicit_borrows.put(self.gpa, eid, expected);
                    return;
                } else |_| {}
            }
        }

        self.unifier.unifyMono(actual, expected) catch {
            try self.diags.addError(self.gpa, .type_mismatch, expr.span, "type mismatch in expression", .{});
        };
    }

    fn negativeLiteral(self: *Checker, expr: ast_mod.ExprId) bool {
        const kind = self.ast.exprs.items[expr.index()].kind;
        return kind == .unary and kind.unary.op == .neg and self.ast.exprs.items[kind.unary.operand.index()].kind == .int_lit;
    }

    fn contextualizeLiterals(self: *Checker, eid: ast_mod.ExprId, ty: MonoTypeId) void {
        switch (self.ast.exprs.items[eid.index()].kind) {
            .int_lit => self.out.expr_types[eid.index()] = ty,
            .unary => |u| if (u.op == .neg) self.contextualizeLiterals(u.operand, ty),
            .binary => |b| switch (b.op) {
                .add, .sub, .mul, .div, .rem, .add_wrap, .sub_wrap, .mul_wrap, .add_sat, .sub_sat, .bit_and, .bit_or, .bit_xor, .shl, .shr => {
                    self.contextualizeLiterals(b.lhs, ty);
                    self.contextualizeLiterals(b.rhs, ty);
                },
                else => {},
            },
            .if_expr => |e| {
                self.contextualizeLiterals(e.then_branch, ty);
                if (e.else_branch) |other| self.contextualizeLiterals(other, ty);
            },
            .match_expr => |m| for (m.arms) |arm| self.contextualizeLiterals(arm.body, ty),
            .block => |b| if (b.tail) |tail| self.contextualizeLiterals(tail, ty),
            else => {},
        }
    }

    fn inferMono(self: *Checker, eid: ast_mod.ExprId) anyerror!MonoTypeId {
        const raw = try self.inferMonoInner(eid);
        const resolved = self.unifier.resolveMono(raw);
        self.out.expr_types[eid.index()] = resolved;
        return resolved;
    }

    fn writablePlace(self: *Checker, eid: ast_mod.ExprId) bool {
        const expr = self.ast.exprs.items[eid.index()];
        return switch (expr.kind) {
            .path => switch (self.resolved.expr_res[eid.index()]) {
                .local => |lid| self.resolved.getLocal(lid).is_mut,
                else => false,
            },
            .unary => |u| u.op == .deref and self.writableBase(u.operand),
            .field => |f| self.writableBase(f.base),
            .index => |ix| self.writableBase(ix.base),
            else => false,
        };
    }

    fn writableBase(self: *Checker, eid: ast_mod.ExprId) bool {
        return switch (self.out.type_arena.getMono(self.unifier.resolveMono(self.out.expr_types[eid.index()]))) {
            .ref_ty => |r| r.kind != .shared and !self.crossesSharedView(eid),
            .raw_ptr => |p| p.is_mut,
            else => self.writablePlace(eid),
        };
    }

    fn crossesSharedView(self: *Checker, eid: ast_mod.ExprId) bool {
        const base_expr = switch (self.ast.exprs.items[eid.index()].kind) {
            .unary => |u| if (u.op == .deref) u.operand else return false,
            .field => |field| field.base,
            .index => |index| index.base,
            else => return false,
        };
        const ty = self.out.type_arena.getMono(self.unifier.resolveMono(self.out.expr_types[base_expr.index()]));
        return (ty == .ref_ty and ty.ref_ty.kind == .shared) or self.crossesSharedView(base_expr);
    }

    fn inferMonoInner(self: *Checker, eid: ast_mod.ExprId) anyerror!MonoTypeId {
        const expr = self.ast.exprs.items[eid.index()];
        return switch (expr.kind) {
            .multi_index, .range_expr, .float_lit => blk: {
                try self.diags.addError(self.gpa, .unsupported_feature, expr.span, "type checking for {s} is not implemented", .{@tagName(expr.kind)});
                break :blk .err_ty;
            },
            .int_lit => if (self.out.expr_types[eid.index()] == .unit) .u32_ty else self.out.expr_types[eid.index()],
            .bool_lit => .bool_ty,
            .char_lit => .char_ty,
            .string_lit => try self.out.type_arena.addMono(self.gpa, .{ .ref_ty = .{ .kind = .shared, .inner = .str_ty } }),
            .unit_lit => .unit,
            .continue_expr => .never,
            .path => blk: {
                const res = self.resolved.expr_res[eid.index()];
                break :blk switch (res) {
                    .local => |lid| self.unifier.resolveMono(self.out.local_types[lid.index()]),
                    .def => |did| blk2: {
                        if (self.out.def_to_static.get(did)) |sid| {
                            break :blk2 self.out.getStatic(sid).ty;
                        }
                        if (self.out.def_to_fn.get(did)) |fid| {
                            const f = self.out.getFn(fid);
                            break :blk2 try self.out.type_arena.addMono(self.gpa, .{ .fn_mono = .{
                                .is_unsafe = f.is_unsafe or f.is_extern,
                                .params = f.param_types,
                                .ret = f.ret_type,
                            } });
                        }
                        const dinfo = self.resolved.getDef(did);
                        if (dinfo.kind == .variant_def and dinfo.parent_def != .none) {
                            if (self.out.def_to_typedef.get(dinfo.parent_def)) |td_id| {
                                const td = self.out.type_arena.getTypeDef(td_id);
                                var args = try self.gpa.alloc(MonoTypeId, td.generic_params.len);
                                defer self.gpa.free(args);
                                for (0..args.len) |i| args[i] = try self.unifier.freshVar();
                                break :blk2 try self.out.type_arena.addMono(self.gpa, .{ .named = .{
                                    .def = td_id,
                                    .args = try self.out.type_arena.dupeSlice(MonoTypeId, args),
                                } });
                            }
                        }
                        break :blk2 try self.unifier.freshVar();
                    },
                    .builtin => |bk| switch (bk) {
                        .none_ctor => blk2: {
                            const tv = try self.unifier.freshVar();
                            break :blk2 try self.out.type_arena.addMono(self.gpa, .{ .named = .{
                                .def = self.out.builtin_option,
                                .args = try self.out.type_arena.dupeSlice(MonoTypeId, &.{tv}),
                            } });
                        },
                        else => try self.unifier.freshVar(),
                    },
                    else => .err_ty,
                };
            },
            .unary => |u| blk: {
                if (self.negativeLiteral(eid) and self.out.expr_types[u.operand.index()] == .unit)
                    self.out.expr_types[u.operand.index()] = .i32_ty;
                const inner = try self.inferMono(u.operand);
                const res_inner = self.unifier.resolveMono(inner);
                const inner_mono = self.out.type_arena.getMono(res_inner);
                // Rule 3 (`grammar.md`): `&mut p` where `p` is already `&mut T` is a reborrow `&mut *p`!
                if (u.op == .ref_mut and inner_mono == .ref_ty and inner_mono.ref_ty.kind == .exclusive) {
                    try self.out.mut_reborrow_exprs.put(self.gpa, eid, {});
                    break :blk res_inner;
                }
                if ((u.op == .ref_mut or u.op == .ref_out) and !self.writablePlace(u.operand))
                    try self.diags.addError(self.gpa, .borrow_conflict, expr.span, "exclusive borrow requires a writable place", .{});
                if ((u.op == .not and inner_mono != .bool_ty) or
                    (u.op == .neg and inner_mono != .int_ty))
                    try self.diags.addError(self.gpa, .type_mismatch, expr.span, "invalid operand for {s}", .{@tagName(u.op)});
                break :blk switch (u.op) {
                    .neg => res_inner,
                    .not => .bool_ty,
                    .ref_shared => try self.out.type_arena.addMono(self.gpa, .{ .ref_ty = .{ .kind = .shared, .inner = res_inner } }),
                    .ref_mut => try self.out.type_arena.addMono(self.gpa, .{ .ref_ty = .{ .kind = .exclusive, .inner = res_inner } }),
                    .ref_out => try self.out.type_arena.addMono(self.gpa, .{ .ref_ty = .{ .kind = .out, .inner = res_inner } }),
                    .deref => switch (inner_mono) {
                        .ref_ty => |r| r.inner,
                        .raw_ptr => |p| blk2: {
                            if (!self.in_unsafe) {
                                try self.diags.addError(self.gpa, .unsafe_required, expr.span, "dereferencing raw pointer requires `unsafe` block", .{});
                            }
                            break :blk2 p.inner;
                        },
                        .named => |n| blk2: {
                            const td = self.out.type_arena.getTypeDef(n.def);
                            if (td.builtin == .box_ty and n.args.len >= 1) {
                                if (self.isPinnedType(n.args[0])) {
                                    try self.diags.addError(self.gpa, .type_mismatch, expr.span, "cannot unbox a `pinned` type", .{});
                                }
                                break :blk2 n.args[0];
                            }
                            break :blk2 try self.unifier.freshVar();
                        },
                        else => try self.unifier.freshVar(),
                    },
                };
            },
            .binary => |b| blk: {
                const lt = try self.inferMono(b.lhs);
                if (self.out.type_arena.getMono(self.unifier.resolveMono(lt)) == .int_ty and self.ast.exprs.items[b.lhs.index()].kind != .int_lit)
                    self.contextualizeLiterals(b.rhs, self.unifier.resolveMono(lt));
                const rt = try self.inferMono(b.rhs);
                var rlt = self.unifier.resolveMono(lt);
                var rrt = self.unifier.resolveMono(rt);
                if (self.negativeLiteral(b.lhs) and self.ast.exprs.items[b.rhs.index()].kind != .int_lit and self.out.type_arena.getMono(rrt) == .int_ty) {
                    self.contextualizeLiterals(b.lhs, rrt);
                    rlt = try self.inferMono(b.lhs);
                } else if (self.ast.exprs.items[b.lhs.index()].kind == .int_lit and self.out.type_arena.getMono(rrt) == .int_ty) {
                    rlt = rrt;
                    self.out.expr_types[b.lhs.index()] = rlt;
                } else if (self.ast.exprs.items[b.rhs.index()].kind == .int_lit and self.out.type_arena.getMono(rlt) == .int_ty) {
                    rrt = rlt;
                    self.out.expr_types[b.rhs.index()] = rrt;
                }
                const left = self.out.type_arena.getMono(rlt);
                const right = self.out.type_arena.getMono(rrt);
                const valid = switch (b.op) {
                    .log_and, .log_or => left == .bool_ty and right == .bool_ty,
                    .assign => true,
                    .eq, .ne, .lt, .le, .gt, .ge => if (left == .int_ty or right == .int_ty or left == .bool_ty or right == .bool_ty) std.meta.activeTag(left) == std.meta.activeTag(right) and (left != .int_ty or left.int_ty.eql(right.int_ty)) else true,
                    else => left == .int_ty and right == .int_ty and left.int_ty.eql(right.int_ty),
                };
                if (!valid) try self.diags.addError(self.gpa, .type_mismatch, expr.span, "invalid operand types for {s}", .{@tagName(b.op)});
                break :blk switch (b.op) {
                    .eq, .ne, .lt, .le, .gt, .ge, .log_and, .log_or => .bool_ty,
                    .assign, .add_assign, .sub_assign, .mul_assign, .div_assign, .rem_assign => blk2: {
                        if (!self.writablePlace(b.lhs)) try self.diags.addError(self.gpa, .borrow_conflict, expr.span, "assignment requires a writable place", .{});
                        if (rlt != .err_ty and rrt != .err_ty) {
                            self.unifier.unifyMono(rlt, rrt) catch {
                                try self.diags.addError(self.gpa, .type_mismatch, expr.span, "assignment type mismatch", .{});
                            };
                        }
                        break :blk2 .unit;
                    },
                    else => rlt,
                };
            },
            .try_op => |inner| blk: {
                const ity = try self.inferMono(inner);
                break :blk switch (self.out.type_arena.getMono(self.unifier.resolveMono(ity))) {
                    .named => |n| if (n.args.len >= 1) n.args[0] else try self.unifier.freshVar(),
                    else => try self.unifier.freshVar(),
                };
            },
            .field => |f| blk: {
                const base_ty = self.unifier.resolveMono(try self.inferMono(f.base));
                const stripped = self.stripRefAndMmio(base_ty);
                switch (self.out.type_arena.getMono(stripped)) {
                    .named => |n| {
                        const td = self.out.type_arena.getTypeDef(n.def);
                        for (td.fields) |fd| {
                            if (fd.name == f.name) break :blk fd.ty;
                        }
                    },
                    else => {},
                }
                break :blk try self.unifier.freshVar();
            },
            .index => |ix| blk: {
                const bty = self.stripRefAndMmio(self.unifier.resolveMono(try self.inferMono(ix.base)));
                _ = try self.inferMono(ix.idx);
                break :blk switch (self.out.type_arena.getMono(bty)) {
                    .slice => |el| el,
                    .array => |ar| ar.elem,
                    .named => |n| if (self.out.type_arena.getTypeDef(n.def).builtin == .vec_ty and n.args.len >= 1) n.args[0] else try self.unifier.freshVar(),
                    else => try self.unifier.freshVar(),
                };
            },
            .call => |c| try self.inferCall(eid, c),
            .method_call => |mc| try self.inferMethodCall(eid, mc),
            .struct_lit => |sl| blk: {
                for (sl.fields) |f| _ = try self.inferMono(f.value);
                const res = self.resolved.expr_res[eid.index()];
                if (res == .def) {
                    if (self.out.def_to_typedef.get(res.def)) |td_id| {
                        const td = self.out.type_arena.getTypeDef(td_id);
                        const fields = td.fields;
                        if (fields.len != sl.fields.len)
                            try self.diags.addError(self.gpa, .type_mismatch, expr.span, "wrong constructor field count", .{});
                        for (fields) |field| {
                            for (sl.fields) |init| {
                                if (init.name == field.name) break;
                            } else try self.diags.addError(self.gpa, .type_mismatch, expr.span, "missing field `{s}`", .{self.interner.resolve(field.name)});
                        }
                        var targs = try self.gpa.alloc(MonoTypeId, sl.type_args.len);
                        defer self.gpa.free(targs);
                        for (sl.type_args, 0..) |ta, ti| targs[ti] = try self.lowerTypeExpr(ta);
                        break :blk try self.out.type_arena.addMono(self.gpa, .{ .named = .{
                            .def = td_id,
                            .args = try self.out.type_arena.dupeSlice(MonoTypeId, targs),
                        } });
                    }
                }
                break :blk try self.unifier.freshVar();
            },
            .tuple_lit => |elems| blk: {
                var ts = try self.gpa.alloc(MonoTypeId, elems.len);
                defer self.gpa.free(ts);
                for (elems, 0..) |e, i| ts[i] = try self.inferMono(e);
                break :blk try self.out.type_arena.addMono(self.gpa, .{ .tuple = try self.out.type_arena.dupeSlice(MonoTypeId, ts) });
            },
            .array_lit => |elems| blk: {
                const elem_ty: MonoTypeId = if (elems.len > 0) try self.inferMono(elems[0]) else try self.unifier.freshVar();
                for (elems[1..]) |e| {
                    const et = try self.inferMono(e);
                    _ = self.unifier.unifyMono(elem_ty, et) catch {};
                }
                break :blk try self.out.type_arena.addMono(self.gpa, .{ .array = .{ .elem = elem_ty, .len = elems.len } });
            },
            .block => |blk_e| blk: {
                for (blk_e.stmts) |sid| {
                    const st = self.ast.stmts.items[sid.index()];
                    switch (st.kind) {
                        .let_stmt => |ls| {
                            var bound_ty: MonoTypeId = if (ls.ty) |t| try self.lowerTypeExpr(t) else try self.unifier.freshVar();
                            if (ls.init) |ie| {
                                if (ls.ty != null) {
                                    try self.checkMono(ie, bound_ty);
                                } else {
                                    bound_ty = try self.inferMono(ie);
                                }
                            }
                            try self.bindPatternType(ls.pattern, self.unifier.resolveMono(bound_ty));
                        },
                        .expr_stmt => |es| _ = try self.inferMono(es.expr),
                        .item_stmt => {},
                    }
                }
                if (blk_e.tail) |t| break :blk try self.inferMono(t);
                break :blk .unit;
            },
            .unsafe_block => |blk_e| blk: {
                const prev = self.in_unsafe;
                self.in_unsafe = true;
                defer self.in_unsafe = prev;
                break :blk try self.inferMono(blk_e);
            },
            .if_expr => |ife| blk: {
                const cond_ty = try self.inferMono(ife.cond);
                self.unifier.unifyMono(cond_ty, .bool_ty) catch {
                    try self.diags.addError(self.gpa, .type_mismatch, expr.span, "`if` condition must be `bool`", .{});
                };
                const then_ty = try self.inferMono(ife.then_branch);
                if (ife.else_branch) |eb| {
                    const else_ty = try self.inferMono(eb);
                    if (then_ty == .never) break :blk else_ty;
                    if (else_ty == .never) break :blk then_ty;
                    self.unifier.unifyMono(then_ty, else_ty) catch {
                        try self.diags.addError(self.gpa, .type_mismatch, expr.span, "`if` and `else` branch types do not match", .{});
                    };
                    break :blk self.unifier.resolveMono(then_ty);
                }
                break :blk .unit;
            },
            .match_expr => |me| blk: {
                const scr_ty = self.unifier.resolveMono(try self.inferMono(me.scrutinee));
                try self.checkMatchExhaustiveness(expr.span, scr_ty, me.arms);
                var result_ty: MonoTypeId = try self.unifier.freshVar();
                for (me.arms) |arm| {
                    try self.bindPatternType(arm.pattern, scr_ty);
                    const pk = self.ast.patterns.items[arm.pattern.index()].kind;
                    const sk = self.out.type_arena.getMono(scr_ty);
                    if (pk == .int_lit and sk == .int_ty and !literalFits(pk.int_lit, sk.int_ty, false))
                        try self.diags.addError(self.gpa, .type_mismatch, arm.span, "integer pattern exceeds the scrutinee type", .{});
                    if ((pk == .bool_lit and sk != .bool_ty) or (pk == .int_lit and sk != .int_ty))
                        try self.diags.addError(self.gpa, .type_mismatch, arm.span, "pattern type differs from match scrutinee", .{});
                    if (arm.guard) |g| try self.checkMono(g, .bool_ty);
                    const bty = try self.inferMono(arm.body);
                    if (bty == .never) continue;
                    self.unifier.unifyMono(result_ty, bty) catch {
                        try self.diags.addError(self.gpa, .type_mismatch, arm.span, "`match` arm type mismatch", .{});
                    };
                    result_ty = self.unifier.resolveMono(result_ty);
                }
                break :blk result_ty;
            },
            .while_expr => |we| blk: {
                _ = try self.inferMono(we.cond);
                _ = try self.inferMono(we.body);
                break :blk .unit;
            },
            .loop_expr => |body| blk: {
                _ = try self.inferMono(body);
                break :blk .unit;
            },
            .for_expr => |fe| blk: {
                _ = try self.inferMono(fe.iter);
                const elem_ty = try self.unifier.freshVar();
                try self.bindPatternType(fe.pattern, elem_ty);
                _ = try self.inferMono(fe.body);
                break :blk .unit;
            },
            .closure => |cl| blk: {
                var pmonos = try self.gpa.alloc(MonoTypeId, cl.params.len);
                defer self.gpa.free(pmonos);
                for (cl.params, 0..) |cp, i| {
                    pmonos[i] = if (cp.ty) |ct| try self.lowerTypeExpr(ct) else try self.unifier.freshVar();
                    if (self.resolved.fn_locals.get(self.cur_fn_def)) |locals| {
                        for (locals) |lid| {
                            const li = self.resolved.getLocal(lid);
                            if (li.name == cp.name and li.span.start == cp.span.start) {
                                self.out.local_types[lid.index()] = pmonos[i];
                            }
                        }
                    }
                }
                const body_ty = try self.inferMono(cl.body);
                break :blk try self.analyzeClosure(eid, cl, pmonos, body_ty);
            },
            .return_expr => |rv| blk: {
                if (rv) |e| {
                    try self.checkMono(e, self.cur_fn_ret);
                } else if (self.cur_fn_ret != .unit) try self.diags.addError(self.gpa, .type_mismatch, expr.span, "return requires a value", .{});
                break :blk .never;
            },
            .break_expr => |bv| blk: {
                if (bv) |e| _ = try self.inferMono(e);
                break :blk .never;
            },
            .become_expr => |be| blk: {
                const ct = try self.inferMono(be);
                self.unifier.unifyMono(ct, self.cur_fn_ret) catch {
                    try self.diags.addError(self.gpa, .type_mismatch, expr.span, "`become` tail call return type mismatch", .{});
                };
                break :blk .never;
            },
            .ascribe => |asc| blk: {
                const ty = try self.lowerTypeExpr(asc.ty);
                try self.checkMono(asc.expr, ty);
                break :blk ty;
            },
        };
    }

    fn rejectNamedArgs(self: *Checker, args: []const ast_mod.ExprId) !void {
        for (args) |arg| {
            if (self.ast.exprs.items[arg.index()].argument_label != null) {
                try self.diags.addError(self.gpa, .invalid_named_argument, self.ast.exprs.items[arg.index()].span, "named arguments are only allowed in struct or variant constructors", .{});
            }
        }
    }

    fn inferMethodCall(self: *Checker, eid: ast_mod.ExprId, mc: anytype) anyerror!MonoTypeId {
        const expr = self.ast.exprs.items[eid.index()];
        try self.rejectNamedArgs(mc.args);
        const recv_ty = self.unifier.resolveMono(try self.inferMono(mc.receiver));
        const mname = self.interner.resolve(mc.method);
        if (std.mem.eql(u8, mname, "len")) {
            for (mc.args) |a| _ = try self.inferMono(a);
            return .usize_ty;
        }
        if (std.mem.eql(u8, mname, "push")) {
            for (mc.args) |a| _ = try self.inferMono(a);
            if (!self.writableBase(mc.receiver)) try self.diags.addError(self.gpa, .borrow_conflict, expr.span, "push requires a writable receiver", .{});
            return .unit;
        }
        const write = std.mem.eql(u8, mname, "write");
        if (write or std.mem.eql(u8, mname, "read")) {
            const recv = self.out.type_arena.getMono(self.stripRefAndMmio(recv_ty));
            if (recv == .named and recv.named.def == self.out.builtin_reg) {
                const args = recv.named.args;
                if (args.len != 2) {
                    try self.diags.addError(self.gpa, .type_mismatch, expr.span, "Reg requires element and access types", .{});
                    return .err_ty;
                }
                const access = self.out.type_arena.getMono(args[1]);
                if (access != .named or (access.named.def != self.reg_rw and access.named.def != (if (write) self.reg_wo else self.reg_ro)))
                    try self.diags.addError(self.gpa, .type_mismatch, expr.span, "register access mode forbids this operation", .{});
                if (mc.args.len != @intFromBool(write)) {
                    try self.diags.addError(self.gpa, .type_mismatch, expr.span, "wrong register method argument count", .{});
                } else if (write) {
                    if (!self.writableBase(mc.receiver)) try self.diags.addError(self.gpa, .borrow_conflict, expr.span, "register write requires a writable receiver", .{});
                    const receiver_ref = try self.out.type_arena.addMono(self.gpa, .{ .ref_ty = .{ .kind = .exclusive, .inner = self.stripRefAndMmio(recv_ty) } });
                    try self.out.receiver_borrows.put(self.gpa, eid, receiver_ref);
                    try self.checkMono(mc.args[0], args[0]);
                }
                return if (write) .unit else args[0];
            }
        }

        // Look up inherent method first, then UFCS free function `f(receiver, args...)`
        const stripped = self.stripRefAndMmio(recv_ty);
        var matched_fn: ?FnId = null;
        if (self.out.type_arena.getMono(stripped) == .named) {
            const td_id = self.out.type_arena.getMono(stripped).named.def;
            for (self.out.fns.items) |fn_info| {
                if (fn_info.is_method and fn_info.owner_type == td_id and fn_info.name == mc.method) {
                    matched_fn = fn_info.id;
                    break;
                }
            }
        }
        if (matched_fn == null) {
            for (self.out.fns.items) |fn_info| {
                if (!fn_info.is_method and fn_info.name == mc.method and fn_info.param_types.len == mc.args.len + 1) {
                    matched_fn = fn_info.id;
                    break;
                }
            }
        }
        if (matched_fn) |fid| {
            const f = self.out.getFn(fid);
            try self.out.method_targets.put(self.gpa, eid, fid);
            if ((f.is_unsafe or f.is_extern) and !self.in_unsafe) {
                try self.diags.addError(self.gpa, .unsafe_required, expr.span, "calling unsafe or extern function `{s}` requires `unsafe` block", .{self.interner.resolve(f.name)});
            }
            const subst = try self.buildCallSubst(f, mc.type_args, expr.span);
            defer self.gpa.free(subst);
            const ret_inst = try self.unifier.substMono(f.ret_type, subst);

            if (f.param_types.len > 0) {
                const exp_recv = try self.unifier.substMono(f.param_types[0], subst);
                const exp_recv_ty = self.out.type_arena.getMono(self.unifier.resolveMono(exp_recv));
                const act_recv_ty = self.out.type_arena.getMono(recv_ty);
                if (exp_recv_ty == .ref_ty) {
                    if (exp_recv_ty.ref_ty.kind == .exclusive) {
                        // Method receiver auto-mut-borrow (`v.push(7)`, `u.write_byte(b)`):
                        // requires receiver to be a writable place or already `&mut`!
                        if (!self.writableBase(mc.receiver)) {
                            try self.diags.addError(self.gpa, .borrow_conflict, expr.span, "mutating method call requires a writable receiver", .{});
                        }
                        if (act_recv_ty != .ref_ty or act_recv_ty.ref_ty.kind != .exclusive) {
                            try self.out.receiver_borrows.put(self.gpa, eid, exp_recv);
                        }
                        self.unifier.unifyMono(stripped, exp_recv_ty.ref_ty.inner) catch {
                            try self.diags.addError(self.gpa, .type_mismatch, expr.span, "method receiver type mismatch", .{});
                        };
                    } else if (exp_recv_ty.ref_ty.kind == .shared) {
                        if (act_recv_ty != .ref_ty) {
                            try self.out.receiver_borrows.put(self.gpa, eid, exp_recv);
                        }
                        self.unifier.unifyMono(stripped, exp_recv_ty.ref_ty.inner) catch {
                            try self.diags.addError(self.gpa, .type_mismatch, expr.span, "method receiver type mismatch", .{});
                        };
                    } else {
                        self.unifier.unifyMono(recv_ty, exp_recv) catch {
                            try self.diags.addError(self.gpa, .type_mismatch, expr.span, "method receiver type mismatch", .{});
                        };
                    }
                } else {
                    self.unifier.unifyMono(recv_ty, exp_recv) catch {
                        try self.diags.addError(self.gpa, .type_mismatch, expr.span, "method receiver type mismatch", .{});
                    };
                }
            }
            for (mc.args, 0..) |arg, i| {
                if (i + 1 < f.param_types.len) {
                    const exp_arg = try self.unifier.substMono(f.param_types[i + 1], subst);
                    try self.checkMono(arg, exp_arg);
                } else {
                    _ = try self.inferMono(arg);
                }
            }
            if (subst.len != 0) {
                const args = try self.out.arena.allocator().alloc(MonoTypeId, subst.len);
                for (subst, args) |sub, *arg| arg.* = sub.repl;
                try self.out.call_type_args.put(self.gpa, eid, args);
            }
            return self.unifier.resolveMono(ret_inst);
        }

        for (mc.args) |a| _ = try self.inferMono(a);
        return try self.unifier.freshVar();
    }

    fn buildCallSubst(self: *Checker, f: *const tir.TypedFnInfo, explicit_type_args: []const ast_mod.TypeExprId, span: Span) ![]unify_mod.SubstEntry {
        var subst = try self.gpa.alloc(unify_mod.SubstEntry, f.generic_params.len);
        errdefer self.gpa.free(subst);
        if (explicit_type_args.len > 0 and explicit_type_args.len != f.generic_params.len) {
            try self.diags.addError(self.gpa, .type_mismatch, span, "wrong number of explicit type arguments", .{});
        }
        for (f.generic_params, 0..) |_, i| {
            const repl = if (i < explicit_type_args.len)
                try self.lowerTypeExpr(explicit_type_args[i])
            else
                try self.unifier.freshVar();
            subst[i] = .{ .idx = @intCast(i), .repl = repl };
        }
        return subst;
    }

    fn inferCall(self: *Checker, eid: ast_mod.ExprId, c: anytype) anyerror!MonoTypeId {
        const span = self.ast.exprs.items[eid.index()].span;
        const callee_res = self.resolved.expr_res[c.callee.index()];
        switch (callee_res) {
            .builtin => |bk| switch (bk) {
                .box_new_fn => {
                    try self.rejectNamedArgs(c.args);
                    const inner = if (c.args.len > 0) try self.inferMono(c.args[0]) else .unit;
                    if (!self.out.type_arena.propsOf(inner).escape)
                        try self.diags.addError(self.gpa, .escape_violation, span, "Box element must satisfy Escape", .{});
                    return try self.out.type_arena.addMono(self.gpa, .{ .named = .{
                        .def = self.out.builtin_box,
                        .args = try self.out.type_arena.dupeSlice(MonoTypeId, &.{inner}),
                    } });
                },
                .unbox_fn => {
                    try self.rejectNamedArgs(c.args);
                    if (c.args.len != 1) {
                        try self.diags.addError(self.gpa, .type_mismatch, span, "`unbox` expects exactly one `Box<T>` argument", .{});
                        return .err_ty;
                    }
                    const arg_ty = self.unifier.resolveMono(try self.inferMono(c.args[0]));
                    switch (self.out.type_arena.getMono(arg_ty)) {
                        .named => |n| {
                            const td = self.out.type_arena.getTypeDef(n.def);
                            if (td.builtin == .box_ty and n.args.len >= 1) {
                                if (self.isPinnedType(n.args[0])) {
                                    try self.diags.addError(self.gpa, .type_mismatch, span, "cannot `unbox` a `pinned` type", .{});
                                }
                                return n.args[0];
                            }
                        },
                        else => {},
                    }
                    try self.diags.addError(self.gpa, .type_mismatch, span, "`unbox` requires a `Box<T>` value", .{});
                    return .err_ty;
                },
                .some_ctor => {
                    const inner = if (c.args.len > 0) try self.inferMono(c.args[0]) else .unit;
                    return try self.out.type_arena.addMono(self.gpa, .{ .named = .{
                        .def = self.out.builtin_option,
                        .args = try self.out.type_arena.dupeSlice(MonoTypeId, &.{inner}),
                    } });
                },
                .ok_ctor => {
                    const ok_ty = if (c.args.len > 0) try self.inferMono(c.args[0]) else .unit;
                    const err_ty = try self.unifier.freshVar();
                    return try self.out.type_arena.addMono(self.gpa, .{ .named = .{
                        .def = self.out.builtin_result,
                        .args = try self.out.type_arena.dupeSlice(MonoTypeId, &.{ ok_ty, err_ty }),
                    } });
                },
                .err_ctor => {
                    const ok_ty = try self.unifier.freshVar();
                    const err_ty = if (c.args.len > 0) try self.inferMono(c.args[0]) else .unit;
                    return try self.out.type_arena.addMono(self.gpa, .{ .named = .{
                        .def = self.out.builtin_result,
                        .args = try self.out.type_arena.dupeSlice(MonoTypeId, &.{ ok_ty, err_ty }),
                    } });
                },
                .panic_fn => {
                    try self.rejectNamedArgs(c.args);
                    for (c.args) |a| _ = try self.inferMono(a);
                    return .never;
                },
                else => {
                    try self.rejectNamedArgs(c.args);
                    for (c.args) |a| _ = try self.inferMono(a);
                    return .unit;
                },
            },
            .def => |did| {
                if (self.out.def_to_fn.get(did)) |fid| {
                    try self.rejectNamedArgs(c.args);
                    const f = self.out.getFn(fid);
                    if ((f.is_unsafe or f.is_extern) and !self.in_unsafe) {
                        try self.diags.addError(
                            self.gpa,
                            .unsafe_required,
                            span,
                            "calling unsafe or extern function `{s}` requires `unsafe` block",
                            .{self.interner.resolve(f.name)},
                        );
                    }
                    const subst = try self.buildCallSubst(f, c.type_args, span);
                    defer self.gpa.free(subst);
                    const ret_inst = try self.unifier.substMono(f.ret_type, subst);

                    if (c.args.len != f.param_types.len)
                        try self.diags.addError(self.gpa, .type_mismatch, span, "wrong function argument count", .{});
                    for (c.args, 0..) |arg, i| {
                        if (i < f.param_types.len) {
                            const exp_mono = try self.unifier.substMono(f.param_types[i], subst);
                            try self.checkMono(arg, exp_mono);
                        } else {
                            _ = try self.inferMono(arg);
                        }
                    }
                    if (subst.len != 0) {
                        const args = try self.out.arena.allocator().alloc(MonoTypeId, subst.len);
                        for (subst, args) |sub, *arg| arg.* = sub.repl;
                        try self.out.call_type_args.put(self.gpa, eid, args);
                    }
                    return self.unifier.resolveMono(ret_inst);
                }
                const dinfo = self.resolved.getDef(did);
                if (dinfo.kind == .struct_def) {
                    // Positional struct constructor `Point(1, 2)`
                    for (c.args) |a| _ = try self.inferMono(a);
                    if (self.out.def_to_typedef.get(did)) |td_id| {
                        const td = self.out.type_arena.getTypeDef(td_id);
                        if (c.args.len != td.fields.len)
                            try self.diags.addError(self.gpa, .type_mismatch, span, "wrong constructor field count", .{});
                        var args = try self.gpa.alloc(MonoTypeId, td.generic_params.len);
                        defer self.gpa.free(args);
                        for (0..args.len) |i| args[i] = if (i < c.type_args.len) try self.lowerTypeExpr(c.type_args[i]) else try self.unifier.freshVar();
                        return try self.out.type_arena.addMono(self.gpa, .{ .named = .{
                            .def = td_id,
                            .args = try self.out.type_arena.dupeSlice(MonoTypeId, args),
                        } });
                    }
                }
                if (dinfo.kind == .variant_def and dinfo.parent_def != .none) {
                    for (c.args) |a| _ = try self.inferMono(a);
                    if (self.out.def_to_typedef.get(dinfo.parent_def)) |td_id| {
                        const td = self.out.type_arena.getTypeDef(td_id);
                        var args = try self.gpa.alloc(MonoTypeId, td.generic_params.len);
                        defer self.gpa.free(args);
                        for (0..args.len) |i| args[i] = if (i < c.type_args.len) try self.lowerTypeExpr(c.type_args[i]) else try self.unifier.freshVar();
                        return try self.out.type_arena.addMono(self.gpa, .{ .named = .{
                            .def = td_id,
                            .args = try self.out.type_arena.dupeSlice(MonoTypeId, args),
                        } });
                    }
                }
            },
            else => {},
        }

        try self.rejectNamedArgs(c.args);
        const callee_ty_id = try self.inferMono(c.callee);
        const callee = self.out.type_arena.getMono(callee_ty_id);

        // Generic type parameter with a callable bound: `fn apply<f: (mut u32 -> u32)>(mut f: f, ...)`
        if (callee == .type_param and self.cur_fn_def != .none) {
            if (self.out.def_to_fn.get(self.cur_fn_def)) |cur_fid| {
                const cur_f = self.out.getFn(cur_fid);
                if (callee.type_param.index < cur_f.generic_params.len) {
                    if (cur_f.generic_params[callee.type_param.index].callable_bound) |cb| {
                        if (cb.kind == .fn_mut and !self.writableBase(c.callee)) {
                            try self.diags.addError(self.gpa, .borrow_conflict, span, "calling `mut` function value requires a mutable binding or `&mut` view", .{});
                        }
                        if (c.args.len != cb.params.len) try self.diags.addError(self.gpa, .type_mismatch, span, "wrong function argument count", .{});
                        for (c.args[0..@min(c.args.len, cb.params.len)], 0..) |arg, i| try self.checkMono(arg, cb.params[i]);
                        return cb.ret;
                    }
                }
            }
        }

        const params: []const MonoTypeId = switch (callee) {
            .fn_mono => |f| blk: {
                if (f.kind == .fn_mut and !self.writableBase(c.callee)) {
                    try self.diags.addError(self.gpa, .borrow_conflict, span, "calling `mut` function value requires a mutable binding or `&mut` view", .{});
                }
                break :blk f.params;
            },
            .closure => |id| blk: {
                const ci = self.out.type_arena.getClosure(id);
                if (ci.kind == .fn_mut and !self.writableBase(c.callee)) {
                    try self.diags.addError(self.gpa, .borrow_conflict, span, "calling `mut` closure requires a mutable binding or `&mut` view", .{});
                }
                break :blk ci.param_types;
            },
            else => {
                try self.diags.addError(self.gpa, .type_mismatch, span, "expected callable value", .{});
                return .err_ty;
            },
        };
        if (callee == .fn_mono and callee.fn_mono.is_unsafe and !self.in_unsafe)
            try self.diags.addError(self.gpa, .unsafe_required, span, "unsafe function call requires unsafe block", .{});
        if (c.args.len != params.len) try self.diags.addError(self.gpa, .type_mismatch, span, "wrong function argument count", .{});
        for (c.args[0..@min(c.args.len, params.len)], 0..) |arg, i| try self.checkMono(arg, params[i]);
        return if (callee == .fn_mono) callee.fn_mono.ret else self.out.type_arena.getClosure(callee.closure).ret_type;
    }

    fn stripRefAndMmio(self: *const Checker, ty: MonoTypeId) MonoTypeId {
        var cur = self.unifier.resolveMono(ty);
        var depth: usize = 0;
        while (depth < 8) : (depth += 1) {
            switch (self.out.type_arena.getMono(cur)) {
                .ref_ty => |r| cur = self.unifier.resolveMono(r.inner),
                .named => |n| {
                    const td = self.out.type_arena.getTypeDef(n.def);
                    if ((td.builtin == .mmio_ty or td.builtin == .box_ty) and n.args.len >= 1) {
                        cur = self.unifier.resolveMono(n.args[0]);
                    } else return cur;
                },
                else => return cur,
            }
        }
        return cur;
    }

    fn bindPatternType(self: *Checker, pid: ast_mod.PatternId, ty: MonoTypeId) anyerror!void {
        const pat = self.ast.patterns.items[pid.index()];
        switch (pat.kind) {
            .literal, .borrow, .alternatives => return error.UnsupportedPattern,
            .wildcard, .int_lit, .bool_lit => {},
            .ident => {
                if (self.resolved.pat_res[pid.index()] == .local) {
                    const lid = self.resolved.pat_res[pid.index()].local;
                    self.out.local_types[lid.index()] = ty;
                }
            },
            .path => {
                if (self.resolved.pat_res[pid.index()] == .local) {
                    const lid = self.resolved.pat_res[pid.index()].local;
                    self.out.local_types[lid.index()] = ty;
                }
            },
            .tuple => |elems| {
                const resolved = self.unifier.resolveMono(ty);
                const t_elems: ?[]const MonoTypeId = switch (self.out.type_arena.getMono(resolved)) {
                    .tuple => |es| es,
                    else => null,
                };
                for (elems, 0..) |e, i| {
                    const ety = if (t_elems != null and i < t_elems.?.len) t_elems.?[i] else try self.unifier.freshVar();
                    try self.bindPatternType(e, ety);
                }
            },
            .variant_tuple => |vt| {
                const res = self.resolved.pat_res[pid.index()];
                var field_tys: ?[]const types.FieldDef = null;
                if (res == .def) {
                    const dinfo = self.resolved.getDef(res.def);
                    if (dinfo.kind == .variant_def and dinfo.parent_def != .none) {
                        if (self.out.def_to_typedef.get(dinfo.parent_def)) |td_id| {
                            const td = self.out.type_arena.getTypeDef(td_id);
                            if (dinfo.sub_index < td.variants.len) {
                                field_tys = td.variants[dinfo.sub_index].fields;
                            }
                        }
                    }
                }
                for (vt.elems, 0..) |e, i| {
                    const ety = if (field_tys != null and i < field_tys.?.len) field_tys.?[i].ty else try self.unifier.freshVar();
                    try self.bindPatternType(e, ety);
                }
            },
            .struct_pat => |sp| {
                const resolved = self.unifier.resolveMono(ty);
                const td_opt: ?*const types.TypeDef = switch (self.out.type_arena.getMono(resolved)) {
                    .named => |n| self.out.type_arena.getTypeDef(n.def),
                    else => null,
                };
                for (sp.fields) |f| {
                    var fty: MonoTypeId = try self.unifier.freshVar();
                    if (td_opt) |td| {
                        for (td.fields) |df| {
                            if (df.name == f.name) {
                                fty = df.ty;
                                break;
                            }
                        }
                    }
                    if (f.pattern) |sub| {
                        try self.bindPatternType(sub, fty);
                    } else if (self.resolved.fn_locals.get(self.cur_fn_def)) |locals| {
                        for (locals) |lid| {
                            const li = self.resolved.getLocal(lid);
                            if (li.name == f.name and li.span.start == f.span.start) {
                                self.out.local_types[lid.index()] = fty;
                            }
                        }
                    }
                }
            },
        }
    }

    // -------------------------------------------------------------------------
    // Stage 3a: Closure Capture Analysis & Kind Determination
    // -------------------------------------------------------------------------
    fn analyzeClosure(self: *Checker, eid: ast_mod.ExprId, cl: anytype, param_monos: []const MonoTypeId, ret_mono: MonoTypeId) anyerror!MonoTypeId {
        var captures: std.ArrayList(tir.CaptureEntry) = .empty;
        defer captures.deinit(self.gpa);

        try self.collectFreeCaptures(cl.body, cl.params, &captures);

        var kind: types.FnTraitKind = .fn_shared;
        var captures_view = false;
        var cap_tys = try self.gpa.alloc(MonoTypeId, captures.items.len);
        defer self.gpa.free(cap_tys);

        for (captures.items, 0..) |cap, i| {
            cap_tys[i] = cap.ty;
            if (!self.out.type_arena.propsOf(cap.ty).escape) captures_view = true;
            // Non-move closures capturing by shared/exclusive reference are non-Escape views!
            if (!cl.is_move and (cap.mutated or (!cap.moved and !self.out.type_arena.isCopy(cap.ty)))) {
                captures_view = true;
            }
            if (cap.moved) {
                kind = .fn_once;
            } else if (cap.mutated and kind != .fn_once) {
                kind = .fn_mut;
            }
        }
        if (cl.is_move and captures.items.len > 0) {
            for (captures.items) |cap| {
                if (!self.out.type_arena.isCopy(cap.ty)) {
                    kind = .fn_once;
                }
            }
        }

        const cid = try self.out.type_arena.addClosure(self.gpa, .{
            .id = @fromBackingInt(@intCast(0)),
            .kind = kind,
            .is_move = cl.is_move,
            .captures_view = captures_view,
            .param_types = try self.out.type_arena.dupeSlice(MonoTypeId, param_monos),
            .ret_type = ret_mono,
            .capture_types = try self.out.type_arena.dupeSlice(MonoTypeId, cap_tys),
        });
        try self.out.expr_closure.put(self.gpa, eid, cid);
        try self.out.closure_captures.put(self.gpa, cid, try self.out.arena.allocator().dupe(tir.CaptureEntry, captures.items));

        const closure_mono = try self.out.type_arena.addMono(self.gpa, .{ .closure = cid });
        self.out.expr_types[eid.index()] = closure_mono;
        return closure_mono;
    }

    fn collectFreeCaptures(self: *Checker, eid: ast_mod.ExprId, cl_params: []const ast_mod.ClosureParam, out: *std.ArrayList(tir.CaptureEntry)) anyerror!void {
        const expr = self.ast.exprs.items[eid.index()];
        switch (expr.kind) {
            .path => {
                if (self.resolved.expr_res[eid.index()] == .local) {
                    const lid = self.resolved.expr_res[eid.index()].local;
                    const linfo = self.resolved.getLocal(lid);
                    for (cl_params) |cp| {
                        if (cp.name == linfo.name and cp.span.start == linfo.span.start) return;
                    }
                    for (out.items) |c| if (c.local == lid) return;
                    const ty = self.unifier.resolveMono(self.out.local_types[lid.index()]);
                    try out.append(self.gpa, .{
                        .local = lid,
                        .ty = ty,
                        .mutated = false,
                        .moved = !self.out.type_arena.isCopy(ty),
                    });
                }
            },
            .unary => |u| {
                try self.collectFreeCaptures(u.operand, cl_params, out);
                if (u.op == .ref_mut) {
                    if (self.resolved.expr_res[u.operand.index()] == .local) {
                        const lid = self.resolved.expr_res[u.operand.index()].local;
                        for (out.items) |*c| if (c.local == lid) {
                            c.mutated = true;
                            c.moved = false;
                        };
                    }
                }
            },
            .binary => |b| {
                try self.collectFreeCaptures(b.lhs, cl_params, out);
                try self.collectFreeCaptures(b.rhs, cl_params, out);
                if (b.op == .assign or b.op == .add_assign or b.op == .sub_assign or b.op == .mul_assign or b.op == .div_assign or b.op == .rem_assign) {
                    if (self.resolved.expr_res[b.lhs.index()] == .local) {
                        const lid = self.resolved.expr_res[b.lhs.index()].local;
                        for (out.items) |*c| if (c.local == lid) {
                            c.mutated = true;
                        };
                    }
                }
            },
            .call => |c| {
                try self.collectFreeCaptures(c.callee, cl_params, out);
                for (c.args) |a| try self.collectFreeCaptures(a, cl_params, out);
            },
            .method_call => |mc| {
                try self.collectFreeCaptures(mc.receiver, cl_params, out);
                for (mc.args) |a| try self.collectFreeCaptures(a, cl_params, out);
            },
            .field => |f| try self.collectFreeCaptures(f.base, cl_params, out),
            .index => |ix| {
                try self.collectFreeCaptures(ix.base, cl_params, out);
                try self.collectFreeCaptures(ix.idx, cl_params, out);
            },
            .block => |blk| {
                for (blk.stmts) |sid| {
                    switch (self.ast.stmts.items[sid.index()].kind) {
                        .let_stmt => |ls| if (ls.init) |ie| try self.collectFreeCaptures(ie, cl_params, out),
                        .expr_stmt => |es| try self.collectFreeCaptures(es.expr, cl_params, out),
                        .item_stmt => {},
                    }
                }
                if (blk.tail) |t| try self.collectFreeCaptures(t, cl_params, out);
            },
            .if_expr => |ife| {
                try self.collectFreeCaptures(ife.cond, cl_params, out);
                try self.collectFreeCaptures(ife.then_branch, cl_params, out);
                if (ife.else_branch) |eb| try self.collectFreeCaptures(eb, cl_params, out);
            },
            .match_expr => |me| {
                try self.collectFreeCaptures(me.scrutinee, cl_params, out);
                for (me.arms) |arm| {
                    if (arm.guard) |g| try self.collectFreeCaptures(g, cl_params, out);
                    try self.collectFreeCaptures(arm.body, cl_params, out);
                }
            },
            .while_expr => |we| {
                try self.collectFreeCaptures(we.cond, cl_params, out);
                try self.collectFreeCaptures(we.body, cl_params, out);
            },
            .loop_expr => |body| try self.collectFreeCaptures(body, cl_params, out),
            .for_expr => |fe| {
                try self.collectFreeCaptures(fe.iter, cl_params, out);
                try self.collectFreeCaptures(fe.body, cl_params, out);
            },
            .struct_lit => |sl| for (sl.fields) |fld| try self.collectFreeCaptures(fld.value, cl_params, out),
            .tuple_lit, .array_lit => |es| for (es) |e| try self.collectFreeCaptures(e, cl_params, out),
            .unsafe_block => |blk_e| try self.collectFreeCaptures(blk_e, cl_params, out),
            .try_op => |inner| try self.collectFreeCaptures(inner, cl_params, out),
            .return_expr, .break_expr => |rv| if (rv) |e| try self.collectFreeCaptures(e, cl_params, out),
            .become_expr => |be| try self.collectFreeCaptures(be, cl_params, out),
            .ascribe => |asc| try self.collectFreeCaptures(asc.expr, cl_params, out),
            .closure => |inner_cl| try self.collectFreeCaptures(inner_cl.body, cl_params, out),
            else => {},
        }
    }

    // -------------------------------------------------------------------------
    // Stage 3b: Pattern Exhaustiveness Checking
    // -------------------------------------------------------------------------
    fn checkMatchExhaustiveness(self: *Checker, span: Span, scr_ty: MonoTypeId, arms: []const ast_mod.MatchArm) !void {
        for (arms) |arm| {
            if (arm.guard != null) continue;
            const p = self.ast.patterns.items[arm.pattern.index()];
            if (p.kind == .wildcard or p.kind == .ident) return;
        }

        const resolved = self.unifier.resolveMono(scr_ty);
        switch (self.out.type_arena.getMono(resolved)) {
            .bool_ty => {
                var has_true = false;
                var has_false = false;
                for (arms) |arm| {
                    if (arm.guard != null) continue;
                    const p = self.ast.patterns.items[arm.pattern.index()];
                    if (p.kind == .bool_lit) {
                        if (p.kind.bool_lit) has_true = true else has_false = true;
                    }
                }
                if (!has_true or !has_false) {
                    try self.diags.addError(self.gpa, .non_exhaustive_match, span, "non-exhaustive `match` on `bool`", .{});
                }
            },
            .named => |n| {
                const td = self.out.type_arena.getTypeDef(n.def);
                if (td.kind == .enum_def and td.variants.len > 0) {
                    const covered = try self.gpa.alloc(bool, td.variants.len);
                    defer self.gpa.free(covered);
                    @memset(covered, false);

                    for (arms) |arm| {
                        if (arm.guard != null) continue;
                        const pres = self.resolved.pat_res[arm.pattern.index()];
                        if (pres == .def) {
                            const dinfo = self.resolved.getDef(pres.def);
                            if (dinfo.kind == .variant_def and dinfo.sub_index < covered.len) {
                                covered[dinfo.sub_index] = true;
                            }
                        }
                    }
                    for (covered, 0..) |c, vi| {
                        if (!c) {
                            try self.diags.addError(
                                self.gpa,
                                .non_exhaustive_match,
                                span,
                                "non-exhaustive `match`: missing variant `{s}`",
                                .{self.interner.resolve(td.variants[vi].name)},
                            );
                        }
                    }
                }
            },
            .int_ty => {
                try self.diags.addError(self.gpa, .non_exhaustive_match, span, "non-exhaustive `match` on integer type (missing `_` arm)", .{});
            },
            else => {},
        }
    }
};

test "Sema enforces Escape, unsafe, match exhaustiveness, coherence, named-arg rules, and pub from privacy" {
    const gpa = std.testing.allocator;
    const src =
        \\type Color = Red | Green | Blue
        \\type BadHolder(r: &u32)
        \\view type GoodView(r: &u32)
        \\fn bad_match(c: Color) -> u32 {
        \\    match c {
        \\        Red -> 1
        \\        Green -> 2
        \\    }
        \\}
        \\fn bad_ptr(p: *u32) -> u32 { *p }
        \\trait Foo {}
        \\type Bar = Bar
        \\instance Foo<Bar> {}
        \\instance Foo<Bar> {}
        \\fn helper(x: u32) -> u32 = x
        \\fn bad_named() -> u32 = helper(x: 1)
        \\pub type Secret(pub ok: u32, hidden: u32)
        \\pub fn leak_from(s: &Secret) -> &u32 from s.hidden = &s.hidden
    ;
    var interner = try Interner.init(gpa);
    defer interner.deinit(gpa);
    var diags: DiagnosticBag = .{};
    defer diags.deinit(gpa);

    var ast = try syntax.parseSource(gpa, .none, src, &interner, &diags);
    defer ast.deinit(gpa);
    var resolved = try resolve.resolveModule(gpa, &ast, &interner, &diags);
    defer resolved.deinit(gpa);
    var typed = try typecheckModule(gpa, &ast, &resolved, &interner, &diags);
    defer typed.deinit(gpa);

    try std.testing.expect(diags.hasCode(.escape_violation));
    try std.testing.expect(diags.hasCode(.non_exhaustive_match));
    try std.testing.expect(diags.hasCode(.unsafe_required));
    try std.testing.expect(diags.hasCode(.overlapping_impl));
    try std.testing.expect(diags.hasCode(.invalid_named_argument));
    try std.testing.expect(diags.hasCode(.private_field_in_from));
}
