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
const RhoTypeId = types.RhoTypeId;
const PolyTypeId = types.PolyTypeId;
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
        const def = resolved.expr_res[expr.kind.call.callee.index()].def;
        const f = out.getFn(out.def_to_fn.get(def).?);
        for (entry.value_ptr.*, f.generic_params) |*arg, param| {
            arg.* = try checker.unifier.resolveDeep(arg.*);
            const props = out.type_arena.propsOf(arg.*);
            if ((param.require_discard and !props.discard) or (param.require_escape and !props.escape))
                try diags.addError(gpa, .trait_not_implemented, expr.span, "type argument violates its Discard or Escape bound", .{});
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
    next_trait_id: u32 = 10, // reserve 0..9 for builtin traits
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
                    const layout: types.StructLayout = if (s.is_extern)
                        .@"extern"
                    else if (s.packed_backing) |pb| blk: {
                        const backing_mono = try self.lowerTypeExpr(pb);
                        const it: types.IntType = switch (self.out.type_arena.getMono(backing_mono)) {
                            .int_ty => |i| i,
                            else => .{ .signed = false, .bits = 32 },
                        };
                        break :blk .{ .packed_int = it };
                    } else .default;

                    const td_id = try self.out.type_arena.addTypeDef(self.gpa, .{
                        .id = .none,
                        .name = s.name,
                        .kind = .struct_def,
                        .is_view = s.is_view,
                        .is_linear = s.is_linear,
                        .is_pinned = s.is_pinned,
                        .derive_copy = derive_copy,
                        .layout = layout,
                    });
                    try self.out.def_to_typedef.put(self.gpa, d.id, td_id);
                },
                .enum_decl => |e| {
                    var derive_copy = false;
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
                        fields[i] = .{ .name = f.name, .ty = fty };
                        // Design doc p. 5: non-Escape fields require `view struct`!
                        if (!s.is_view and !self.out.type_arena.propsOf(fty).escape) {
                            try self.diags.addError(
                                self.gpa,
                                .escape_violation,
                                f.span,
                                "field `{s}` has non-Escape view type; struct `{s}` must be declared `view struct`",
                                .{ self.interner.resolve(f.name), self.interner.resolve(s.name) },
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
                            try vfields.append(self.gpa, .{ .name = .empty, .ty = try self.lowerTypeExpr(pt) });
                        }
                        for (v.named_fields) |nf| {
                            try vfields.append(self.gpa, .{ .name = nf.name, .ty = try self.lowerTypeExpr(nf.ty) });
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
        // First pass: statics (so `uses(...)` on functions can map DefId -> StaticId)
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
                .is_mut = st.is_mut,
                .is_late = st.is_late,
                .ty = ty,
                .init = st.init,
            });
            try self.out.def_to_static.put(self.gpa, d.id, sid);
        }

        // Second pass: functions & impl methods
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
        if (f.is_suspend) try self.diags.addError(self.gpa, .unsupported_feature, f.span, "suspend calling convention is not implemented", .{});
        const gparams = try self.lowerGenericParams(f.generic_params);

        var param_monos = try self.gpa.alloc(MonoTypeId, f.params.len);
        defer self.gpa.free(param_monos);
        var param_polys = try self.gpa.alloc(PolyTypeId, f.params.len);
        defer self.gpa.free(param_polys);

        for (f.params, 0..) |p, i| {
            param_polys[i] = try self.lowerPolyTypeExpr(p.ty);
            param_monos[i] = try self.lowerTypeExpr(p.ty);
        }

        const ret_ty = if (f.ret_type) |rt| try self.lowerTypeExpr(rt) else MonoTypeId.unit;

        // Bind parameter LocalIds to their lowered types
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

        var is_interrupt = false;
        var interrupt_name: ?SymbolId = null;
        for (f.attrs) |attr| {
            if (std.mem.eql(u8, self.interner.resolve(attr.name), "interrupt")) {
                is_interrupt = true;
                interrupt_name = attr.arg;
            }
        }

        // Declared bounds: from(...) and uses(...)
        var bounds: types.DeclaredBounds = .{};
        if (self.resolved.fn_from_targets.get(def_id)) |targets| {
            bounds.has_from_clause = true;
            const slots = try self.out.arena.allocator().alloc(types.OriginSlot, targets.len);
            const arena = &self.out.type_arena;
            for (targets, slots) |t, *slot| {
                slot.* = if (t.is_deref) types.OriginSlot.pointee(t.param_index, &.{}) else .{ .param = t.param_index };
                if (t.fields.len == 0) continue;
                const fields = try self.out.arena.allocator().alloc(u16, t.fields.len);
                var ty = arena.getMono(param_monos[t.param_index]);
                if (ty != .ref_ty) {
                    try self.diags.addError(self.gpa, .type_mismatch, f.span, "field origin requires a view parameter", .{});
                    continue;
                }
                ty = arena.getMono(ty.ref_ty.inner);
                for (t.fields, fields) |name, *idx| {
                    const members: []const types.FieldDef = if (ty == .named) arena.getTypeDef(ty.named.def).fields else &.{};
                    for (members, 0..) |field, j| {
                        if (field.name != name) continue;
                        idx.* = @intCast(j);
                        ty = arena.getMono(field.ty);
                        break;
                    } else {
                        try self.diags.addError(self.gpa, .unresolved_name, f.span, "unknown field `{s}` in from clause", .{self.interner.resolve(name)});
                        break;
                    }
                } else slot.* = types.OriginSlot.pointee(t.param_index, fields);
            }
            bounds.from_slots = slots;
        }
        if (self.resolved.fn_uses_targets.get(def_id)) |statics| {
            bounds.has_uses_clause = true;
            var sids: std.ArrayList(StaticId) = .empty;
            defer sids.deinit(self.gpa);
            for (statics) |sd| {
                if (self.out.def_to_static.get(sd)) |sid| try sids.append(self.gpa, sid);
            }
            bounds.uses_statics = try self.out.arena.allocator().dupe(StaticId, sids.items);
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
            .is_interrupt = is_interrupt,
            .interrupt_name = interrupt_name,
            .is_method = is_method,
            .owner_type = owner_td,
            .generic_params = gparams,
            .param_locals = try self.out.arena.allocator().dupe(LocalId, param_locals.items),
            .param_types = try self.out.arena.allocator().dupe(MonoTypeId, param_monos),
            .param_polys = try self.out.arena.allocator().dupe(PolyTypeId, param_polys),
            .ret_type = ret_ty,
            .declared_bounds = bounds,
            .body = f.body,
        });
        try self.out.def_to_fn.put(self.gpa, def_id, fn_id);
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

            // Coherence: check overlapping impls for (trait_id, target_def)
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
            // Design doc p. 5: static can only hold Escape types!
            if (!self.out.type_arena.propsOf(st.ty).escape) {
                try self.diags.addError(
                    self.gpa,
                    .escape_violation,
                    st.span,
                    "static `{s}` cannot store non-Escape view type",
                    .{self.interner.resolve(st.name)},
                );
            }
            if (st.init) |ie| {
                const expected_rho = try self.out.type_arena.addRho(self.gpa, .{ .mono = st.ty });
                try self.checkRho(ie, expected_rho);
            }
        }
    }

    fn checkAllFns(self: *Checker) !void {
        for (self.out.fns.items) |fn_info| {
            const body = fn_info.body orelse continue;
            self.cur_fn_ret = fn_info.ret_type;
            self.cur_fn_def = fn_info.def_id;
            self.in_unsafe = fn_info.is_unsafe;
            const expected_rho = try self.out.type_arena.addRho(self.gpa, .{ .mono = fn_info.ret_type });
            try self.checkRho(body, expected_rho);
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
            var markers: types.EffectMarkers = .{};
            for (gp.bounds) |b| {
                if (b.path.len == 0) continue;
                const bname = self.interner.resolve(b.path[0]);
                if (b.relaxed and std.mem.eql(u8, bname, "Discard")) req_discard = false;
                if (b.relaxed and std.mem.eql(u8, bname, "Escape")) req_escape = false;
                if (std.mem.eql(u8, bname, "NoAlloc")) markers.no_alloc = true;
                if (std.mem.eql(u8, bname, "NoPanic")) markers.no_panic = true;
                if (std.mem.eql(u8, bname, "NoBlock")) markers.no_block = true;
            }
            out_list[i] = .{
                .name = gp.name,
                .require_discard = req_discard,
                .require_escape = req_escape,
                .effect_markers = markers,
            };
        }
        return try self.out.type_arena.dupeSlice(types.GenericParamDef, out_list);
    }

    fn lowerPolyTypeExpr(self: *Checker, tid: ast_mod.TypeExprId) anyerror!PolyTypeId {
        const te = self.ast.types.items[tid.index()];
        switch (te.kind) {
            .quantified => |q| {
                const body = try self.lowerPolyTypeExpr(q.body);
                return try self.out.type_arena.addPoly(self.gpa, .{ .quantifiers = try self.lowerGenericParams(q.params), .body = self.out.type_arena.getPoly(body).body });
            },
            .erased_fn => |bounds| {
                const rho = try self.lowerCallableBounds(bounds, .fn_ptr);
                return try self.out.type_arena.addPoly(self.gpa, .{ .body = rho });
            },
            .impl_trait => |it| {
                const q = try self.lowerGenericParams(it.for_params);
                const rho = try self.lowerCallableBounds(it.bounds, .impl_fn);
                return try self.out.type_arena.addPoly(self.gpa, .{ .quantifiers = q, .body = rho });
            },
            .dyn_trait => |dt| {
                const q = try self.lowerGenericParams(dt.for_params);
                const rho = try self.lowerCallableBounds(dt.bounds, .dyn_fn);
                return try self.out.type_arena.addPoly(self.gpa, .{ .quantifiers = q, .body = rho });
            },
            .fn_ptr => |fp| {
                const q = try self.lowerGenericParams(fp.for_params);
                var ppolys = try self.gpa.alloc(PolyTypeId, fp.params.len);
                defer self.gpa.free(ppolys);
                for (fp.params, 0..) |p, i| ppolys[i] = try self.lowerPolyTypeExpr(p);
                const ret_p = if (fp.ret) |r| try self.lowerPolyTypeExpr(r) else try self.out.type_arena.monoToPoly(self.gpa, .unit);
                const rho = try self.out.type_arena.addRho(self.gpa, .{ .fn_rho = .{
                    .callable_kind = .fn_ptr,
                    .fn_trait = .fn_shared,
                    .params = try self.out.type_arena.dupeSlice(PolyTypeId, ppolys),
                    .ret = ret_p,
                } });
                return try self.out.type_arena.addPoly(self.gpa, .{ .quantifiers = q, .body = rho });
            },
            else => {
                const m = try self.lowerTypeExpr(tid);
                return try self.out.type_arena.monoToPoly(self.gpa, m);
            },
        }
    }

    fn lowerCallableBounds(self: *Checker, bounds: []const ast_mod.TypeBound, kind: types.CallableKind) anyerror!RhoTypeId {
        var fn_trait: types.FnTraitKind = .fn_shared;
        var markers: types.EffectMarkers = .{};
        var params: []const PolyTypeId = &.{};
        var ret: PolyTypeId = try self.out.type_arena.monoToPoly(self.gpa, .unit);
        var is_fn = false;

        for (bounds) |b| {
            if (b.path.len == 0) continue;
            const name = self.interner.resolve(b.path[0]);
            if (std.mem.eql(u8, name, "NoAlloc")) markers.no_alloc = true;
            if (std.mem.eql(u8, name, "NoPanic")) markers.no_panic = true;
            if (std.mem.eql(u8, name, "NoBlock")) markers.no_block = true;
            if (b.fn_params) |fps| {
                is_fn = true;
                if (std.mem.eql(u8, name, "FnMut")) fn_trait = .fn_mut else if (std.mem.eql(u8, name, "FnOnce")) fn_trait = .fn_once else fn_trait = .fn_shared;
                var pl = try self.gpa.alloc(PolyTypeId, fps.len);
                defer self.gpa.free(pl);
                for (fps, 0..) |fp, i| pl[i] = try self.lowerPolyTypeExpr(fp);
                params = try self.out.type_arena.dupeSlice(PolyTypeId, pl);
                if (b.fn_ret) |fr| ret = try self.lowerPolyTypeExpr(fr);
            }
        }
        if (is_fn) {
            return try self.out.type_arena.addRho(self.gpa, .{ .fn_rho = .{
                .callable_kind = kind,
                .fn_trait = fn_trait,
                .params = params,
                .ret = ret,
                .effect_markers = markers,
            } });
        }
        return try self.out.type_arena.addRho(self.gpa, .{ .mono = .unit });
    }

    fn lowerTypeExpr(self: *Checker, tid: ast_mod.TypeExprId) anyerror!MonoTypeId {
        const te = self.ast.types.items[tid.index()];
        return switch (te.kind) {
            .unit => .unit,
            .quantified => |q| try self.lowerTypeExpr(q.body),
            .erased_fn => try self.unifier.freshVar(),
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
                    .params = try self.out.type_arena.dupeSlice(MonoTypeId, plist),
                    .ret = ret,
                } });
            },
            .impl_trait, .dyn_trait => try self.unifier.freshVar(),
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
                        const it = types.IntType.parseName(self.interner.resolve(sym)) orelse types.IntType{ .signed = false, .bits = 32 };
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
    // Bidirectional Type Checking: Γ ⊢⇓ e : ρ and Γ ⊢⇑ e : ρ (design doc p. 6)
    // -------------------------------------------------------------------------

    fn checkSigma(self: *Checker, eid: ast_mod.ExprId, expected_poly: PolyTypeId, env_types: []const MonoTypeId) anyerror!void {
        const sk = try self.unifier.skolemizeShallow(expected_poly);
        defer self.gpa.free(sk.skolems);
        try self.checkRho(eid, sk.rho);
        self.unifier.checkSkolemEscape(sk.skolems, env_types) catch {
            try self.diags.addError(self.gpa, .skolem_escape, self.ast.exprs.items[eid.index()].span, "skolem brand type escapes its rank-2 scope", .{});
        };
    }

    fn checkRho(self: *Checker, eid: ast_mod.ExprId, expected_rho: RhoTypeId) anyerror!void {
        const expr = self.ast.exprs.items[eid.index()];
        const rho = self.out.type_arena.getRho(expected_rho);

        if (rho == .mono and self.out.type_arena.getMono(self.unifier.resolveMono(rho.mono)) == .int_ty)
            self.contextualizeLiterals(eid, self.unifier.resolveMono(rho.mono));

        // Checking-mode rule for closures (lambda gets expected parameter types directly!)
        if (expr.kind == .closure and rho == .fn_rho) {
            const cl = expr.kind.closure;
            const fn_r = rho.fn_rho;
            const param_count = @min(cl.params.len, fn_r.params.len);
            var pmonos = try self.gpa.alloc(MonoTypeId, cl.params.len);
            defer self.gpa.free(pmonos);

            for (cl.params, 0..) |cp, i| {
                const pty: MonoTypeId = if (cp.ty) |ct|
                    try self.lowerTypeExpr(ct)
                else if (i < param_count) blk: {
                    const p_poly = self.out.type_arena.getPoly(fn_r.params[i]);
                    const p_rho = self.out.type_arena.getRho(p_poly.body);
                    break :blk if (p_rho == .mono) p_rho.mono else try self.unifier.freshVar();
                } else try self.unifier.freshVar();
                pmonos[i] = pty;
                // Bind closure param local type
                if (self.resolved.fn_locals.get(self.cur_fn_def)) |locals| {
                    for (locals) |lid| {
                        const li = self.resolved.getLocal(lid);
                        if (li.name == cp.name and li.span.start == cp.span.start) {
                            self.out.local_types[lid.index()] = pty;
                        }
                    }
                }
            }
            const ret_poly = fn_r.ret;
            const env_tys = &[_]MonoTypeId{self.cur_fn_ret};
            try self.checkSigma(cl.body, ret_poly, env_tys);
            _ = try self.analyzeClosure(eid, cl, pmonos, self.out.expr_types[cl.body.index()]);
            return;
        }

        // Checking-mode rule for integer literal adopts expected integer type width (u3, u8, u64, usize, etc.)
        if (expr.kind == .int_lit and rho == .mono) {
            const exp_m = self.unifier.resolveMono(rho.mono);
            if (self.out.type_arena.getMono(exp_m) == .int_ty) {
                self.out.expr_types[eid.index()] = exp_m;
                return;
            }
        }

        // Otherwise infer and subsume (shallow!)
        const actual_rho = try self.inferRho(eid);
        const act_m = self.rhoToMono(actual_rho);
        const exp_m = self.rhoToMono(expected_rho);
        if (act_m != .err_ty and (exp_m != .err_ty or rho == .fn_rho) and act_m != .never) {
            self.unifier.unifyRhoInvariant(actual_rho, expected_rho) catch |err| {
                const code: base.DiagCode = switch (err) {
                    error.SubsumptionFailed => .subsumption_error,
                    error.SkolemEscape => .skolem_escape,
                    else => .type_mismatch,
                };
                try self.diags.addError(self.gpa, code, expr.span, "type mismatch in expression", .{});
            };
        }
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

    fn rhoToMono(self: *const Checker, rid: RhoTypeId) MonoTypeId {
        return switch (self.out.type_arena.getRho(rid)) {
            .mono => |m| self.unifier.resolveMono(m),
            .fn_rho => .err_ty,
        };
    }

    fn inferRho(self: *Checker, eid: ast_mod.ExprId) anyerror!RhoTypeId {
        const mono = try self.inferMono(eid);
        self.out.expr_types[eid.index()] = self.unifier.resolveMono(mono);
        return try self.out.type_arena.addRho(self.gpa, .{ .mono = self.out.expr_types[eid.index()] });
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
                .def => |did| if (self.out.def_to_static.get(did)) |sid| self.out.getStatic(sid).is_mut or self.out.getStatic(sid).is_late else false,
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
                if ((u.op == .ref_mut or u.op == .ref_out) and !self.writablePlace(u.operand))
                    try self.diags.addError(self.gpa, .borrow_conflict, expr.span, "exclusive borrow requires a writable place", .{});
                if (u.op == .neg and self.out.type_arena.getMono(res_inner) == .int_ty and self.out.type_arena.getMono(res_inner).int_ty.bits > 64) try self.diags.addError(self.gpa, .unsupported_feature, expr.span, "arithmetic wider than 64 bits is not implemented", .{});
                if ((u.op == .not and self.out.type_arena.getMono(res_inner) != .bool_ty) or
                    (u.op == .neg and self.out.type_arena.getMono(res_inner) != .int_ty))
                    try self.diags.addError(self.gpa, .type_mismatch, expr.span, "invalid operand for {s}", .{@tagName(u.op)});
                break :blk switch (u.op) {
                    .neg => res_inner,
                    .not => .bool_ty,
                    .ref_shared => try self.out.type_arena.addMono(self.gpa, .{ .ref_ty = .{ .kind = .shared, .inner = res_inner } }),
                    .ref_mut => try self.out.type_arena.addMono(self.gpa, .{ .ref_ty = .{ .kind = .exclusive, .inner = res_inner } }),
                    .ref_out => try self.out.type_arena.addMono(self.gpa, .{ .ref_ty = .{ .kind = .out, .inner = res_inner } }),
                    .deref => switch (self.out.type_arena.getMono(res_inner)) {
                        .ref_ty => |r| r.inner,
                        .raw_ptr => |p| blk2: {
                            if (!self.in_unsafe) {
                                try self.diags.addError(self.gpa, .unsafe_required, expr.span, "dereferencing raw pointer requires `unsafe` block", .{});
                            }
                            break :blk2 p.inner;
                        },
                        .named => |n| blk2: {
                            const td = self.out.type_arena.getTypeDef(n.def);
                            if (td.builtin == .box_ty and n.args.len >= 1) break :blk2 n.args[0];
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
                if (left == .int_ty and left.int_ty.bits > 64) try self.diags.addError(self.gpa, .unsupported_feature, expr.span, "arithmetic wider than 64 bits is not implemented", .{});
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
                // Auto-deref through &T / &mut T / Mmio<T>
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
            .method_call => |mc| blk: {
                const recv_ty = self.unifier.resolveMono(try self.inferMono(mc.receiver));
                for (mc.args) |a| _ = try self.inferMono(a);
                const mname = self.interner.resolve(mc.method);
                if (std.mem.eql(u8, mname, "len")) break :blk .usize_ty;
                if (std.mem.eql(u8, mname, "push")) {
                    if (!self.writableBase(mc.receiver)) try self.diags.addError(self.gpa, .borrow_conflict, expr.span, "push requires a writable receiver", .{});
                    break :blk .unit;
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
                            try self.checkSigma(mc.args[0], try self.out.type_arena.monoToPoly(self.gpa, args[0]), &.{});
                        }
                        break :blk if (write) .unit else args[0];
                    }
                }
                // Look up inherent method on receiver type
                const stripped = self.stripRefAndMmio(recv_ty);
                if (self.out.type_arena.getMono(stripped) == .named) {
                    const td_id = self.out.type_arena.getMono(stripped).named.def;
                    for (self.out.fns.items) |fn_info| {
                        if (fn_info.is_method and fn_info.owner_type == td_id and fn_info.name == mc.method) {
                            break :blk fn_info.ret_type;
                        }
                    }
                }
                break :blk try self.unifier.freshVar();
            },
            .struct_lit => |sl| blk: {
                for (sl.fields) |f| _ = try self.inferMono(f.value);
                const res = self.resolved.expr_res[eid.index()];
                if (res == .def) {
                    if (self.out.def_to_typedef.get(res.def)) |td_id| {
                        const fields = self.out.type_arena.getTypeDef(td_id).fields;
                        if (fields.len != sl.fields.len)
                            try self.diags.addError(self.gpa, .type_mismatch, expr.span, "wrong constructor field count", .{});
                        for (fields) |field| {
                            for (sl.fields) |init| {
                                if (init.name == field.name) break;
                            } else try self.diags.addError(self.gpa, .type_mismatch, expr.span, "missing field `{s}`", .{self.interner.resolve(field.name)});
                        }
                        break :blk try self.out.type_arena.addMono(self.gpa, .{ .named = .{ .def = td_id, .args = &.{} } });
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
                            // No local `let` generalization (design doc p. 1 & 7)!
                            var bound_ty: MonoTypeId = if (ls.ty) |t| try self.lowerTypeExpr(t) else try self.unifier.freshVar();
                            if (ls.init) |ie| {
                                if (ls.ty != null) {
                                    const exp_poly = try self.lowerPolyTypeExpr(ls.ty.?);
                                    try self.checkSigma(ie, exp_poly, &.{});
                                } else {
                                    bound_ty = try self.inferMono(ie);
                                }
                            }
                            try self.bindPatternType(ls.pattern, self.unifier.resolveMono(bound_ty));
                        },
                        .on_cancel => try self.diags.addError(self.gpa, .unsupported_feature, st.span, "task cancellation is not implemented", .{}),
                        .defer_stmt => |e| _ = try self.inferMono(e),
                        .errdefer_stmt => |e| _ = try self.inferMono(e),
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
                    if (arm.guard) |g| try self.checkRho(g, try self.out.type_arena.addRho(self.gpa, .{ .mono = .bool_ty }));
                    const bty = try self.inferMono(arm.body);
                    if (bty == .never) continue;
                    self.unifier.unifyMono(result_ty, bty) catch {
                        try self.diags.addError(self.gpa, .type_mismatch, arm.span, "`match` arm type mismatch", .{});
                    };
                    result_ty = self.unifier.resolveMono(result_ty);
                }
                break :blk result_ty;
            },
            .wait_expr, .join_expr, .spawn_expr, .scope_expr, .race_expr, .all_expr => blk: {
                try self.diags.addError(self.gpa, .unsupported_feature, expr.span, "task execution is not implemented", .{});
                break :blk .err_ty;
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
                    const exp_rho = try self.out.type_arena.addRho(self.gpa, .{ .mono = self.cur_fn_ret });
                    try self.checkRho(e, exp_rho);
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
                const poly = try self.lowerPolyTypeExpr(asc.ty);
                try self.checkSigma(asc.expr, poly, &.{});
                break :blk try self.lowerTypeExpr(asc.ty);
            },
        };
    }

    fn inferCall(self: *Checker, eid: ast_mod.ExprId, c: anytype) anyerror!MonoTypeId {
        const callee_res = self.resolved.expr_res[c.callee.index()];
        switch (callee_res) {
            .builtin => |bk| switch (bk) {
                .box_new_fn => {
                    const inner = if (c.args.len > 0) try self.inferMono(c.args[0]) else .unit;
                    if (!self.out.type_arena.propsOf(inner).escape)
                        try self.diags.addError(self.gpa, .escape_violation, self.ast.exprs.items[eid.index()].span, "Box element must satisfy Escape", .{});
                    return try self.out.type_arena.addMono(self.gpa, .{ .named = .{
                        .def = self.out.builtin_box,
                        .args = try self.out.type_arena.dupeSlice(MonoTypeId, &.{inner}),
                    } });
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
                    for (c.args) |a| _ = try self.inferMono(a);
                    return .never;
                },
                else => {
                    for (c.args) |a| _ = try self.inferMono(a);
                    return .unit;
                },
            },
            .def => |did| {
                if (self.out.def_to_fn.get(did)) |fid| {
                    const f = self.out.getFn(fid);
                    if ((f.is_unsafe or f.is_extern) and !self.in_unsafe) {
                        try self.diags.addError(
                            self.gpa,
                            .unsafe_required,
                            self.ast.exprs.items[eid.index()].span,
                            "calling unsafe or extern function `{s}` requires `unsafe` block",
                            .{self.interner.resolve(f.name)},
                        );
                    }
                    // Instantiate function generic params with fresh unification vars
                    var subst = try self.gpa.alloc(unify_mod.SubstEntry, f.generic_params.len);
                    defer self.gpa.free(subst);
                    for (f.generic_params, 0..) |_, i| {
                        subst[i] = .{ .idx = @intCast(i), .repl = try self.unifier.freshVar() };
                    }
                    const ret_inst = try self.unifier.substMono(f.ret_type, subst);

                    if (c.args.len != f.param_polys.len)
                        try self.diags.addError(self.gpa, .type_mismatch, self.ast.exprs.items[eid.index()].span, "wrong function argument count", .{});
                    for (c.args, 0..) |arg, i| {
                        if (i < f.param_polys.len) {
                            if (self.ast.exprs.items[arg.index()].argument_label) |label| {
                                const def = self.resolved.getDef(did);
                                if (def.ast_item != .none and self.ast.items.items[def.ast_item.index()].kind == .fn_decl) {
                                    const param = self.ast.items.items[def.ast_item.index()].kind.fn_decl.params[i];
                                    if (label != param.name) try self.diags.addError(self.gpa, .type_mismatch, self.ast.exprs.items[arg.index()].span, "expected argument labelled {s}", .{self.interner.resolve(param.name)});
                                }
                            }
                            const exp_poly = try self.unifier.substPoly(f.param_polys[i], subst);
                            // Check argument against parameter σ (enables rank-2 skolemization + escape check!)
                            try self.checkSigma(arg, exp_poly, &.{ ret_inst, self.cur_fn_ret });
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
                if (dinfo.kind == .variant_def and dinfo.parent_def != .none) {
                    for (c.args) |a| _ = try self.inferMono(a);
                    if (self.out.def_to_typedef.get(dinfo.parent_def)) |td_id| {
                        const td = self.out.type_arena.getTypeDef(td_id);
                        var args = try self.gpa.alloc(MonoTypeId, td.generic_params.len);
                        defer self.gpa.free(args);
                        for (0..args.len) |i| args[i] = try self.unifier.freshVar();
                        return try self.out.type_arena.addMono(self.gpa, .{ .named = .{
                            .def = td_id,
                            .args = try self.out.type_arena.dupeSlice(MonoTypeId, args),
                        } });
                    }
                }
            },
            else => {},
        }
        const span = self.ast.exprs.items[eid.index()].span;
        const callee = self.out.type_arena.getMono(try self.inferMono(c.callee));
        if (callee_res == .local) {
            const l = self.resolved.getLocal(callee_res.local);
            if (l.is_param) {
                const f = self.out.getFn(self.out.def_to_fn.get(self.cur_fn_def).?);
                const rho = self.out.type_arena.getRho(try self.unifier.instantiate(f.param_polys[l.param_index]));
                if (rho == .fn_rho) {
                    if (c.args.len != rho.fn_rho.params.len) try self.diags.addError(self.gpa, .type_mismatch, span, "wrong function argument count", .{});
                    for (c.args[0..@min(c.args.len, rho.fn_rho.params.len)], 0..) |arg, i| try self.checkSigma(arg, rho.fn_rho.params[i], &.{});
                    return self.rhoToMono(try self.unifier.instantiate(rho.fn_rho.ret));
                }
            }
        }
        const params = switch (callee) {
            .fn_mono => |f| f.params,
            .closure => |id| self.out.type_arena.getClosure(id).param_types,
            else => {
                try self.diags.addError(self.gpa, .type_mismatch, span, "expected callable value", .{});
                return .err_ty;
            },
        };
        if (callee == .fn_mono and callee.fn_mono.is_unsafe and !self.in_unsafe)
            try self.diags.addError(self.gpa, .unsafe_required, span, "unsafe function call requires unsafe block", .{});
        if (c.args.len != params.len) try self.diags.addError(self.gpa, .type_mismatch, span, "wrong function argument count", .{});
        for (c.args[0..@min(c.args.len, params.len)], 0..) |arg, i| try self.checkSigma(arg, try self.out.type_arena.monoToPoly(self.gpa, params[i]), &.{});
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
    // Stage 3a: Closure Capture Analysis & Kind Determination (design doc p. 8)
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
                    // Already captured?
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
                if (b.op == .assign or b.op == .add_assign or b.op == .sub_assign) {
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
                        .on_cancel, .defer_stmt => |e| try self.collectFreeCaptures(e, cl_params, out),
                        .errdefer_stmt => |e| try self.collectFreeCaptures(e, cl_params, out),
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
            else => {},
        }
    }

    // -------------------------------------------------------------------------
    // Stage 3b: Pattern Exhaustiveness Checking (design doc p. 2 & 15)
    // -------------------------------------------------------------------------
    fn checkMatchExhaustiveness(self: *Checker, span: Span, scr_ty: MonoTypeId, arms: []const ast_mod.MatchArm) !void {
        // Check if any unguarded arm is a wildcard or catch-all ident binding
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

test "Sema enforces Escape rules, unsafe blocks, match exhaustiveness, and coherence" {
    const gpa = std.testing.allocator;
    const src =
        \\type Color = Red | Green | Blue
        \\type BadHolder(r: &u32)
        \\view type GoodView(r: &u32)
        \\bad_match(c: Color) -> u32 {
        \\    match c {
        \\        Red -> 1
        \\        Green -> 2
        \\    }
        \\}
        \\bad_ptr(p: *u32) -> u32 { *p }
        \\trait Foo {}
        \\type Bar = Bar
        \\instance Foo[Bar] {}
        \\instance Foo[Bar] {}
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
}
