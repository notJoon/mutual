const std = @import("std");
const base = @import("mutual_base");
const syntax = @import("mutual_syntax");
const types = @import("mutual_types");
const resolve = @import("mutual_resolve");
const unify_mod = @import("unify.zig");
const tir = @import("typed_ir.zig");

const Span = base.Span;
const SymbolId = base.SymbolId;
const Ast = syntax.Ast;
const ast_mod = syntax.ast;
const ResolvedModule = resolve.ResolvedModule;
const DefId = resolve.DefId;
const LocalId = resolve.LocalId;
const MonoTypeId = types.MonoTypeId;
const TypeDefId = types.TypeDefId;
const FnId = types.FnId;
const Unifier = unify_mod.Unifier;
const TypedModule = tir.TypedModule;

pub fn typecheckModule(gpa: std.mem.Allocator, ast: *const Ast, resolved: *const ResolvedModule, interner: *base.Interner, diags: *base.DiagnosticBag) !TypedModule {
    var out: TypedModule = .{ .type_arena = try types.TypeArena.init(gpa), .arena = std.heap.ArenaAllocator.init(gpa) };
    errdefer out.deinit(gpa);
    out.expr_types = try gpa.alloc(MonoTypeId, ast.exprs.items.len);
    @memset(out.expr_types, .unit);
    out.local_types = try gpa.alloc(MonoTypeId, resolved.locals.items.len);
    @memset(out.local_types, .unit);

    var c = Checker{ .gpa = gpa, .ast = ast, .resolved = resolved, .interner = interner, .diags = diags, .out = &out, .unifier = Unifier.init(gpa, &out.type_arena) };
    defer c.unifier.deinit();
    defer c.loops.deinit(gpa);
    defer c.wf_seen.deinit(gpa);
    defer c.param_bounds.deinit(gpa);
    defer c.traits.deinit(gpa);
    inline for (@typeInfo(Checker.Builtins).@"struct".field_names) |name| @field(c.builtins, name) = try interner.intern(gpa, name);
    try c.registerBuiltinTypeDefs();
    try c.collectTypeDefsAndTraits();
    try c.populateTypeDefBodies();
    try c.collectStaticsAndFns();
    try c.checkImplCoherence();
    try c.checkAllStatics();
    try c.checkAllFns();

    for (out.expr_types) |*ty| ty.* = try c.unifier.resolveDeep(ty.*);
    inline for (.{ &out.implicit_borrows, &out.receiver_borrows, &out.for_elements }) |map| {
        var values = map.valueIterator();
        while (values.next()) |ty| ty.* = try c.unifier.resolveDeep(ty.*);
    }
    for (out.local_types) |*ty| ty.* = try c.unifier.resolveDeep(ty.*);
    // Revisit inferred captures inside out, preserving closure IDs and bound uses.
    for (ast.exprs.items, 0..) |expr, i| if (expr.kind == .closure) {
        const eid: ast_mod.ExprId = @fromBackingInt(@intCast(i));
        const cid = out.expr_closure.get(eid) orelse continue;
        const ci = out.type_arena.getClosure(cid);
        for (ci.capture_types) |ty| if (c.hasTypeVar(ty)) {
            _ = try c.analyzeClosure(eid, expr.kind.closure, ci.param_types, ci.ret_type);
            break;
        };
    };
    // Closure bodies are lowered as functions numbered after the module's own.
    for (out.type_arena.closures.items, 0..) |*ci, i| {
        const a = out.arena.allocator();
        inline for (.{ "param_types", "capture_types", "field_types" }) |name| {
            const tys = try a.dupe(MonoTypeId, @field(ci, name));
            for (tys) |*t| t.* = try c.unifier.resolveDeep(t.*);
            @field(ci, name) = tys;
        }
        ci.ret_type = try c.unifier.resolveDeep(ci.ret_type);
        ci.env_type = try c.unifier.resolveDeep(ci.env_type);
        ci.body = @fromBackingInt(@intCast(out.fns.items.len + i));
    }
    try checkCallBounds(&c);
    var cap_it = out.closure_captures.valueIterator();
    while (cap_it.next()) |entry| for (@constCast(entry.*)) |*e| {
        e.ty = try c.unifier.resolveDeep(e.ty);
        if (out.type_arena.passModeOf(e.ty) == .out_view) {
            try c.err(.closure_capture_error, resolved.getLocal(e.local).span, "cannot capture an `&out` parameter (rule 21)", .{});
            continue;
        }
        // A later call can establish that an inferred capture contains a view.
        if (e.store) |sp| if (out.type_arena.isViewKind(e.ty)) {
            try c.err(.closure_capture_error, sp, "a closure cannot store into the captured view `{s}` (rule 37)", .{interner.resolve(resolved.getLocal(e.local).name)});
        };
    };
    for (out.fns.items) |f| {
        for (f.param_types) |pt| try c.checkValueType(pt, f.span);
        try c.checkValueType(f.ret_type, f.span);
    }
    for (out.statics.items) |st| try c.checkValueType(st.ty, st.span);
    for (out.local_types, resolved.locals.items) |ty, li| try c.checkValueType(ty, li.span);
    for (out.expr_types, ast.exprs.items) |ty, e| try c.checkTypeArgs(ty, e.span);
    // Every type must be fully inferred: later stages decide moves, drops and layout from it.
    var reported: std.ArrayList(Span) = .empty;
    defer reported.deinit(gpa);
    for (out.local_types, resolved.locals.items) |ty, li| if (c.hasTypeVar(ty)) {
        try reported.append(gpa, li.span);
        try diags.addError(gpa, .type_mismatch, li.span, "cannot infer the type of `{s}`; add a type annotation", .{interner.resolve(li.name)});
    };
    exprs: for (out.expr_types, ast.exprs.items) |ty, e| if (e.kind != .path and c.hasTypeVar(ty)) {
        // One report per place: skip an expression that overlaps something already reported.
        for (reported.items) |r| if (e.span.start <= r.end and r.start <= e.span.end) continue :exprs;
        try reported.append(gpa, e.span);
        try diags.addError(gpa, .type_mismatch, e.span, "cannot infer the type of this expression; add a type annotation", .{});
    };
    return out;
}

fn checkCallBounds(c: *Checker) !void {
    const out = c.out;
    const ast = c.ast;
    const resolved = c.resolved;
    // Signature unification can settle captured types and change the callable kind.
    for (c.callable_requirements.items) |req| {
        const sig = c.callableOf(req.src) orelse continue;
        if (@backingInt(sig.kind) > @backingInt(req.kind)) try c.err(.closure_capture_error, req.span, "callable needs more than the target allows", .{});
        if (req.dyn and !sig.discard) try c.err(.trait_not_implemented, req.span, "a dyn closure must satisfy Discard (rule 36)", .{});
        if (req.escape and !sig.escape) try c.err(.escape_violation, req.span, "an escaping callable cannot capture views", .{});
    }
    var it = out.call_type_args.iterator();
    calls: while (it.next()) |e| {
        c.assumptions = e.value_ptr.assumptions;
        defer c.assumptions = &.{};
        const expr = ast.exprs.items[e.key_ptr.index()];
        const f = out.getFn(e.value_ptr.callee);
        const args = e.value_ptr.args;
        for (args) |*arg| arg.* = try c.unifier.resolveDeep(arg.*);
        for (args, f.generic_params) |arg, param| {
            if ((expr.kind == .path or expr.kind == .field or f.dispatch) and c.hasTypeVar(arg)) {
                try c.err(.type_mismatch, expr.span, "cannot infer the type arguments of this function; give its type", .{});
                continue :calls;
            }
            try c.checkBounds(param, arg, args, expr.span);
        }
        for (f.assumptions) |a| try c.checkBounds(a.bounds, try c.instFieldTy(args, a.ty), args, expr.span);
        for (args) |arg| if (!out.type_arena.propsOf(arg).sized) {
            for (f.param_types) |pt| try c.checkValueType(try c.instFieldTy(args, pt), expr.span);
            try c.checkValueType(try c.instFieldTy(args, f.ret_type), expr.span);
            if (resolved.fn_locals.get(f.def_id)) |locals| for (locals) |lid| {
                const local = resolved.getLocal(lid);
                if (!local.is_param) try c.checkValueType(try c.instFieldTy(args, out.local_types[lid.index()]), local.span);
            };
            break;
        };
        if (f.dispatch) {
            const trait = resolved.getDef(resolved.getDef(f.def_id).parent_def);
            const n = ast.items.items[trait.ast_item.index()].kind.trait_decl.generic_params.len;
            if (n == 0 or args.len < n) continue;
            const found = try c.satisfies(args[0], .{ .name = trait.name, .args = args[1..n] }, &.{});
            if (!found)
                try c.err(if (expr.kind == .method_call) .unresolved_name else .trait_not_implemented, expr.span, "no trait implementation matches these arguments", .{});
        }
    }
}

const Checker = struct {
    const Builtins = struct { Copy: SymbolId, Discard: SymbolId, Escape: SymbolId, Eq: SymbolId, Ord: SymbolId, Self: SymbolId };
    gpa: std.mem.Allocator,
    ast: *const Ast,
    resolved: *const ResolvedModule,
    interner: *base.Interner,
    diags: *base.DiagnosticBag,
    out: *TypedModule,
    unifier: Unifier,
    in_unsafe: bool = false,
    cur_fn_ret: MonoTypeId = .unit,
    cur_fn_def: DefId = .none,
    builtins: Builtins = undefined,
    traits: std.AutoHashMapUnmanaged(SymbolId, *const ast_mod.TraitDecl) = .empty,
    alias_depth: u8 = 0,
    callable_requirements: std.ArrayList(struct { src: MonoTypeId, kind: types.FnTraitKind, dyn: bool = false, escape: bool = false, span: Span }) = .empty,
    /// Expected type of the constructor or call being inferred; lets `w: W<u64> = W(v: 3)` type the literal as `u64`.
    result_hint: ?MonoTypeId = null,
    /// A `&mut p` checked against `&mut &mut T`: it borrows the view `p` itself instead of reborrowing `*p`.
    direct_mut_borrow: ?ast_mod.ExprId = null,
    out_use: ?ast_mod.ExprId = null,
    /// Types of unannotated bindings initialised only from integer literals (`v = 0`): later uses
    /// decide them (grammar rule 26); whatever is still open when the function ends is an error.
    lit_vars: std.ArrayList(struct { ty: MonoTypeId, init: ast_mod.ExprId }) = .empty,
    /// `widen`/`narrow`/`wrap` calls, checked once the function's types are settled.
    conversions: std.ArrayList(struct { eid: ast_mod.ExprId, src: MonoTypeId, dst: MonoTypeId, kind: resolve.BuiltinKind }) = .empty,
    /// Set by a caller whose declared parameter or field type is not `&T`: the next `checkMono` must not insert an implicit borrow.
    no_implicit_borrow: bool = false,
    /// Enclosing loops of the expression being checked. `break_ty` is null for `while`/`for`, which carry no value.
    loops: std.ArrayList(struct { break_ty: ?MonoTypeId, saw_break: bool = false }) = .empty,
    wf_seen: std.AutoHashMapUnmanaged(MonoTypeId, void) = .empty,
    /// Declared bounds of every type parameter that has been lowered, keyed by `owner << 32 | index`.
    param_bounds: std.AutoHashMapUnmanaged(u64, struct { bounds: []const ast_mod.TypeBound, ty: MonoTypeId, props: Properties }) = .empty,
    assumptions: []const tir.Assumption = &.{},

    fn err(self: *Checker, code: base.DiagCode, span: Span, comptime fmt: []const u8, args: anytype) !void {
        try self.diags.addError(self.gpa, code, span, fmt, args);
    }
    fn bdef(self: *const Checker, bk: resolve.BuiltinKind) TypeDefId {
        return self.out.builtins.get(bk);
    }
    fn addMono(self: *Checker, ty: types.MonoType) !MonoTypeId {
        return self.out.type_arena.addMono(self.gpa, ty);
    }
    fn addRef(self: *Checker, kind: types.RefKind, inner: MonoTypeId) !MonoTypeId {
        return self.addMono(.{ .ref_ty = .{ .kind = kind, .inner = inner } });
    }
    fn addNamed(self: *Checker, def: TypeDefId, args: []const MonoTypeId) !MonoTypeId {
        return self.addMono(.{ .named = .{ .def = def, .args = try self.out.type_arena.dupeSlice(MonoTypeId, args) } });
    }
    fn unifyOrErr(self: *Checker, a: MonoTypeId, b: MonoTypeId, code: base.DiagCode, span: Span, comptime msg: []const u8) !void {
        self.unifier.unifyMono(a, b) catch try self.err(code, span, msg, .{});
    }
    fn bindLocalAt(self: *Checker, name: SymbolId, span_start: u32, ty: MonoTypeId) void {
        if (self.resolved.fn_locals.get(self.cur_fn_def)) |ls| {
            for (ls) |lid| {
                const li = self.resolved.getLocal(lid);
                if (li.name == name and li.span.start == span_start) self.out.local_types[lid.index()] = ty;
            }
            return;
        }
        // Trait default methods have no definition of their own, so no per-function local list.
        for (self.resolved.locals.items) |li| {
            if (li.owner_def == self.cur_fn_def and li.name == name and li.span.start == span_start) self.out.local_types[li.id.index()] = ty;
        }
    }
    fn hasDeriveCopy(self: *const Checker, is_copy: bool, attrs: []const ast_mod.Attribute) bool {
        if (is_copy) return true;
        for (attrs) |a| if (std.mem.eql(u8, self.interner.resolve(a.name), "derive") and a.arg != null and a.arg.? == self.builtins.Copy) return true;
        return false;
    }

    fn registerBuiltinTypeDefs(self: *Checker) !void {
        for ([_]struct { []const u8, resolve.BuiltinKind, types.BuiltinTypeKind, bool }{
            .{ "Box", .box_ty, .box_ty, true },
            .{ "Option", .option_ty, .option_ty, false },
            .{ "Result", .result_ty, .result_ty, false },
        }) |s| {
            // Builtin parameters carry no Discard/Escape bound of their own (`Option<&mut a>` is fine);
            // `checkTypeArgs` adds the Escape requirement of `Box`.
            const arity: usize = if (s[2] == .result_ty) 2 else 1;
            const gp = try self.gpa.alloc(types.GenericParamDef, arity);
            defer self.gpa.free(gp);
            const tps = try self.gpa.alloc(MonoTypeId, arity);
            defer self.gpa.free(tps);
            const name = try self.interner.intern(self.gpa, s[0]);
            for (gp, tps, 0..) |*g, *tp, i| {
                g.* = .{ .name = name, .require_discard = false, .require_escape = false };
                tp.* = try self.addMono(.{ .type_param = .{ .owner = builtin_owner, .index = @intCast(i), .name = name, .allow_linear = true, .allow_non_escape = true } });
            }
            const some = try self.interner.intern(self.gpa, "Some");
            const variants: []const types.VariantDef = switch (s[2]) {
                .option_ty => &.{ .{ .name = try self.interner.intern(self.gpa, "None"), .fields = &.{} }, .{ .name = some, .fields = try self.out.type_arena.dupeSlice(types.FieldDef, &.{.{ .name = .empty, .ty = tps[0] }}) } },
                .result_ty => &.{ .{ .name = try self.interner.intern(self.gpa, "Ok"), .fields = try self.out.type_arena.dupeSlice(types.FieldDef, &.{.{ .name = .empty, .ty = tps[0] }}) }, .{ .name = try self.interner.intern(self.gpa, "Err"), .fields = try self.out.type_arena.dupeSlice(types.FieldDef, &.{.{ .name = .empty, .ty = tps[1] }}) } },
                else => &.{},
            };
            self.out.builtins.set(s[1], try self.out.type_arena.addTypeDef(self.gpa, .{
                .id = .none,
                .name = name,
                .kind = if (s[2] == .option_ty or s[2] == .result_ty) .enum_def else .struct_def,
                .has_drop = s[3],
                .builtin = s[2],
                .generic_owner = builtin_owner,
                .generic_params = try self.out.type_arena.dupeSlice(types.GenericParamDef, gp),
                .variants = try self.out.type_arena.dupeSlice(types.VariantDef, variants),
            }));
        }
    }

    /// Owner id of the builtin types' parameters; the resolver numbers user parameter lists from 0.
    const builtin_owner = std.math.maxInt(u32);

    /// The type definition and variant a constructor-like builtin (`Some`, `None`, `Ok`, `Err`) stands for.
    fn builtinCtor(self: *const Checker, bk: resolve.BuiltinKind) ?struct { td: TypeDefId, variant: u32 } {
        return switch (bk) {
            .none_ctor => .{ .td = self.bdef(.option_ty), .variant = 0 },
            .some_ctor => .{ .td = self.bdef(.option_ty), .variant = 1 },
            .ok_ctor => .{ .td = self.bdef(.result_ty), .variant = 0 },
            .err_ctor => .{ .td = self.bdef(.result_ty), .variant = 1 },
            else => null,
        };
    }

    fn collectTypeDefsAndTraits(self: *Checker) !void {
        for (self.resolved.defs.items) |d| if (d.ast_item != .none) switch (self.ast.items.items[d.ast_item.index()].kind) {
            .trait_decl => |*td| try self.traits.put(self.gpa, d.name, td),
            inline .struct_decl, .enum_decl => |decl, tag| try self.out.def_to_typedef.put(self.gpa, d.id, try self.out.type_arena.addTypeDef(self.gpa, .{
                .id = .none,
                .name = decl.name,
                .generic_owner = d.generic_owner,
                .kind = if (tag == .struct_decl) .struct_def else .enum_def,
                .is_pub = decl.is_pub,
                .is_view = decl.is_view,
                .is_linear = decl.is_linear,
                .derive_copy = self.hasDeriveCopy(decl.is_copy, decl.attrs),
                .layout = if (tag == .struct_decl and decl.is_extern) .@"extern" else .default,
            })),
            else => {},
        };
    }

    fn checkMemberModifiers(self: *Checker, td_id: TypeDefId, fty: MonoTypeId, fname: ?SymbolId, span: Span) !void {
        const fp = self.out.type_arena.propsOf(fty);
        const td = self.out.type_arena.getTypeDef(td_id);
        const tn = self.interner.resolve(td.name);
        const fn_str = if (fname) |n| self.interner.resolve(n) else "payload";
        if (!td.is_view and !fp.escape) try self.err(.escape_violation, span, "field `{s}` has non-Escape view type; `{s}` must be declared with `view`", .{ fn_str, tn });
        if (td.derive_copy and !fp.copy) try self.err(.trait_not_implemented, span, "`{s}` is declared `copy` and cannot contain non-Copy field `{s}`", .{ tn, fn_str });
        // Enum linearity follows the payload. Struct fields can be moved independently.
        if (td.kind == .struct_def and !td.is_linear and !fp.discard) try self.err(.type_mismatch, span, "type `{s}` contains linear field `{s}` and must be declared with `linear`", .{ tn, fn_str });
    }

    fn populateTypeDefBodies(self: *Checker) !void {
        // Parameter lists first: lowering a field type checks the arity of every type it names.
        for (self.resolved.defs.items) |d| if (d.ast_item != .none) switch (self.ast.items.items[d.ast_item.index()].kind) {
            inline .struct_decl, .enum_decl => |decl| if (self.out.def_to_typedef.get(d.id)) |td_id| {
                const gp = try self.lowerGenericParams(decl.generic_params);
                self.out.type_arena.getTypeDefMut(td_id).generic_params = gp;
            },
            else => {},
        };
        for (self.resolved.defs.items) |d| if (d.ast_item != .none) switch (self.ast.items.items[d.ast_item.index()].kind) {
            .struct_decl => |s| {
                const td_id = self.out.def_to_typedef.get(d.id) orelse continue;
                const fields = try self.gpa.alloc(types.FieldDef, s.fields.len);
                defer self.gpa.free(fields);
                for (s.fields, 0..) |f, i| {
                    const fty = try self.lowerTypeExpr(f.ty);
                    fields[i] = .{ .is_pub = f.is_pub, .name = f.name, .ty = fty };
                    try self.checkMemberModifiers(td_id, fty, f.name, f.span);
                }
                const td = self.out.type_arena.getTypeDefMut(td_id);
                td.fields = try self.out.type_arena.dupeSlice(types.FieldDef, fields);
            },
            .enum_decl => |e| {
                const td_id = self.out.def_to_typedef.get(d.id) orelse continue;
                const variants = try self.gpa.alloc(types.VariantDef, e.variants.len);
                defer self.gpa.free(variants);
                for (e.variants, 0..) |v, vi| {
                    var vf: std.ArrayList(types.FieldDef) = .empty;
                    defer vf.deinit(self.gpa);
                    for (v.payload_types) |pt| {
                        const fty = try self.lowerTypeExpr(pt);
                        try self.checkMemberModifiers(td_id, fty, null, v.span);
                        try vf.append(self.gpa, .{ .is_pub = true, .name = .empty, .ty = fty });
                    }
                    for (v.named_fields) |nf| {
                        const fty = try self.lowerTypeExpr(nf.ty);
                        try self.checkMemberModifiers(td_id, fty, nf.name, nf.span);
                        try vf.append(self.gpa, .{ .is_pub = true, .name = nf.name, .ty = fty });
                    }
                    variants[vi] = .{ .name = v.name, .fields = try self.out.type_arena.dupeSlice(types.FieldDef, vf.items) };
                }
                const td = self.out.type_arena.getTypeDefMut(td_id);
                td.variants = try self.out.type_arena.dupeSlice(types.VariantDef, variants);
            },
            else => {},
        };
        // Bounds and finite size need every body populated.
        var seen: std.AutoHashMapUnmanaged(TypeDefId, void) = .empty;
        defer seen.deinit(self.gpa);
        for (self.resolved.defs.items) |d| if (self.out.def_to_typedef.get(d.id)) |td_id| {
            const td = self.out.type_arena.getTypeDef(td_id);
            for (td.fields) |f| try self.checkValueType(f.ty, d.span);
            for (td.variants) |v| for (v.fields) |f| try self.checkValueType(f.ty, d.span);
            seen.clearRetainingCapacity();
            if (try self.containsByValue(td_id, td_id, &seen)) try self.err(.type_mismatch, d.span, "type `{s}` contains itself by value and has infinite size; use `Box`", .{self.interner.resolve(td.name)});
        };
    }

    /// Whether a value of `from` stores a value of `target` inline (not behind `Box`, a view or a pointer).
    fn containsByValue(self: *Checker, from: TypeDefId, target: TypeDefId, seen: *std.AutoHashMapUnmanaged(TypeDefId, void)) anyerror!bool {
        if ((try seen.getOrPut(self.gpa, from)).found_existing) return false;
        const td = self.out.type_arena.getTypeDef(from);
        for (td.fields) |f| if (try self.tyContainsByValue(f.ty, target, seen)) return true;
        for (td.variants) |v| for (v.fields) |f| if (try self.tyContainsByValue(f.ty, target, seen)) return true;
        return false;
    }

    fn tyContainsByValue(self: *Checker, ty: MonoTypeId, target: TypeDefId, seen: *std.AutoHashMapUnmanaged(TypeDefId, void)) anyerror!bool {
        switch (self.out.type_arena.getMono(ty)) {
            .named => |n| {
                const bk = self.out.type_arena.getTypeDef(n.def).builtin;
                if (bk == .box_ty) return false;
                if (n.def == target or try self.containsByValue(n.def, target, seen)) return true;
                for (n.args) |a| if (try self.tyContainsByValue(a, target, seen)) return true;
                return false;
            },
            .tuple => |es| {
                for (es) |e| if (try self.tyContainsByValue(e, target, seen)) return true;
                return false;
            },
            .slice => |e| return self.tyContainsByValue(e, target, seen),
            .array => |a| return self.tyContainsByValue(a.elem, target, seen),
            else => return false,
        }
    }

    /// Whether a resolved type still mentions an inference variable.
    fn hasTypeVar(self: *const Checker, ty: MonoTypeId) bool {
        switch (self.out.type_arena.getMono(ty)) {
            .type_var => return true,
            .named => |n| {
                for (n.args) |a| if (self.hasTypeVar(a)) return true;
                return false;
            },
            inline .ref_ty, .raw_ptr => |r| return self.hasTypeVar(r.inner),
            .slice => |e| return self.hasTypeVar(e),
            .array => |a| return self.hasTypeVar(a.elem),
            .tuple => |es| {
                for (es) |e| if (self.hasTypeVar(e)) return true;
                return false;
            },
            .fn_mono => |f| {
                for (f.params) |p| if (self.hasTypeVar(p)) return true;
                return self.hasTypeVar(f.ret);
            },
            .closure => |c| {
                for (c.args) |a| if (self.hasTypeVar(a)) return true;
                const ci = self.out.type_arena.getClosure(c.id);
                for (ci.param_types) |p| if (self.hasTypeVar(self.unifier.resolveMono(p))) return true;
                return self.hasTypeVar(self.unifier.resolveMono(ci.ret_type));
            },
            else => return false,
        }
    }

    /// Checks every type-constructor application inside a fully resolved type against the constructor's declared
    /// bounds: user parameters default to `Discard + Escape`, and `Box` holds only `Escape` types.
    fn checkValueType(self: *Checker, ty: MonoTypeId, span: Span) anyerror!void {
        if (!self.out.type_arena.propsOf(ty).sized) return self.err(.type_mismatch, span, "unsized type requires a pointer", .{});
        try self.checkTypeArgs(ty, span);
    }

    fn checkTypeArgs(self: *Checker, ty: MonoTypeId, span: Span) anyerror!void {
        if ((try self.wf_seen.getOrPut(self.gpa, ty)).found_existing) return;
        const arena = &self.out.type_arena;
        switch (arena.getMono(ty)) {
            .named => |n| {
                const td = arena.getTypeDef(n.def);
                for (n.args, 0..) |a, i| {
                    const p = arena.propsOf(a);
                    if (!p.sized and arena.needsSizedArg(td, i)) try self.err(.type_mismatch, span, "unsized generic argument", .{});
                    const own: ?types.GenericParamDef = if (td.builtin == .none and i < td.generic_params.len) td.generic_params[i] else null;
                    const need_escape = td.builtin == .box_ty or (own != null and own.?.require_escape);
                    const need_discard = own != null and own.?.require_discard;
                    if (need_escape and !p.escape) try self.err(.escape_violation, span, "type argument of `{s}` must satisfy Escape", .{self.interner.resolve(td.name)});
                    if (need_discard and !p.discard) try self.err(.trait_not_implemented, span, "type argument of `{s}` must satisfy Discard", .{self.interner.resolve(td.name)});
                    if (own) |own_gp| {
                        var gp = own_gp;
                        gp.require_discard = false;
                        gp.require_escape = false;
                        try self.checkBounds(gp, self.unifier.resolveMono(a), n.args, span);
                    }
                    try self.checkTypeArgs(a, span);
                }
            },
            inline .ref_ty, .raw_ptr => |r| try self.checkTypeArgs(r.inner, span),
            .slice => |e| try self.checkValueType(e, span),
            .array => |a| try self.checkValueType(a.elem, span),
            .tuple => |es| for (es) |e| try self.checkValueType(e, span),
            .fn_mono => |f| {
                for (f.params) |p| try self.checkValueType(p, span);
                try self.checkValueType(f.ret, span);
            },
            else => {},
        }
    }

    fn collectStaticsAndFns(self: *Checker) !void {
        for (self.resolved.defs.items) |d| if (d.kind == .static_def and d.ast_item != .none) {
            const st = self.ast.items.items[d.ast_item.index()].kind.static_decl;
            const sid: types.StaticId = @fromBackingInt(@intCast(@as(u32, @intCast(self.out.statics.items.len))));
            try self.out.statics.append(self.gpa, .{ .id = sid, .def_id = d.id, .name = st.name, .span = st.span, .is_pub = st.is_pub, .ty = try self.lowerTypeExpr(st.ty), .init = st.init });
            try self.out.def_to_static.put(self.gpa, d.id, sid);
        };
        for (self.resolved.defs.items) |d| {
            if (d.kind == .fn_def and d.ast_item != .none) {
                try self.registerFn(d.id, self.ast.items.items[d.ast_item.index()].kind.fn_decl, null, &.{});
            } else if (d.kind == .method_def and d.parent_def != .none) {
                const im = self.ast.items.items[self.resolved.getDef(d.parent_def).ast_item.index()].kind.impl_decl;
                try self.registerFn(d.id, im.methods[d.sub_index], im, if (im.trait_ref == null) &.{} else im.generic_params);
            } else if (d.kind == .trait_method_def) {
                const td = self.ast.items.items[self.resolved.getDef(d.parent_def).ast_item.index()].kind.trait_decl;
                // A default body is not compiled; an instance must define every method it is called with.
                var decl = td.methods[d.sub_index];
                decl.body = null;
                try self.registerFn(d.id, decl, null, td.generic_params);
                self.out.fns.items[self.out.fns.items.len - 1].dispatch = true;
            }
        }
    }

    /// `outer_generics` are the enclosing instance's parameters; they precede the method's own, matching the resolver's indices.
    fn registerFn(self: *Checker, def_id: DefId, f: ast_mod.FnDecl, im: ?ast_mod.ImplDecl, outer_generics: []const ast_mod.GenericParam) !void {
        const subject = if (self.resolved.getDef(def_id).self_type) |binding| try self.lowerSelf(binding) else null;
        const all_generics = try std.mem.concat(self.gpa, ast_mod.GenericParam, &.{ outer_generics, f.generic_params });
        defer self.gpa.free(all_generics);
        const gparams = try self.lowerGenericParams(all_generics);
        const param_monos = try self.gpa.alloc(MonoTypeId, f.params.len);
        defer self.gpa.free(param_monos);
        for (f.params, 0..) |p, i| param_monos[i] = try self.lowerParamType(p.ty);
        const ret_ty = if (f.ret_type) |rt| try self.lowerTypeExpr(rt) else MonoTypeId.unit;

        var param_locals: std.ArrayList(LocalId) = .empty;
        defer param_locals.deinit(self.gpa);
        if (self.resolved.fn_locals.get(def_id)) |ls| for (ls) |lid| {
            const li = self.resolved.getLocal(lid);
            if (li.is_param and li.param_index < param_monos.len) {
                self.out.local_types[lid.index()] = param_monos[li.param_index];
                try param_locals.append(self.gpa, lid);
            }
        };

        const owner = if (im != null and im.?.trait_ref == null)
            self.out.def_to_typedef.get(self.resolved.type_res[im.?.target_type.index()].def)
        else
            null;
        var bounds: types.DeclaredBounds = .{};
        if (self.resolved.fn_from_targets.get(def_id)) |targets| {
            bounds.has_from_clause = true;
            var slots: std.ArrayList(types.RetOrigin) = .empty;
            const arena = &self.out.type_arena;
            for (targets) |t| {
                if (t.is_disjoint and !f.is_extern and (f.body == null or !self.exprContainsUnsafe(f.body.?)))
                    try self.err(.unsafe_required, f.span, "`from disjoint` requires an `extern fn` or `unsafe` block", .{});
                const pm = arena.getMono(param_monos[t.param_index]);
                var slot: types.OriginSlot = if (t.is_deref and t.fields.len == 0 and pm == .ref_ty and arena.isViewKind(pm.ref_ty.inner)) .{ .content = t.param_index } else if (t.is_deref) types.OriginSlot.pointee(t.param_index, &.{}) else .{ .param = t.param_index };
                if (t.fields.len > 0) {
                    if (pm != .ref_ty and !arena.isViewKind(param_monos[t.param_index])) {
                        try self.err(.type_mismatch, f.span, "field origin requires a view parameter", .{});
                    } else {
                        const fields = try self.out.arena.allocator().alloc(u16, t.fields.len);
                        var ty = arena.getMono(self.autoDeref(param_monos[t.param_index]));
                        for (t.fields, fields) |name, *idx| {
                            const td_opt: ?*const types.TypeDef = if (ty == .named) arena.getTypeDef(ty.named.def) else null;
                            for (if (td_opt) |td| td.fields else &[_]types.FieldDef{}, 0..) |fld, j| if (fld.name == name) {
                                if (f.is_pub and !td_opt.?.visibleInFrom(j, owner))
                                    try self.err(.private_field_in_from, f.span, "`pub fn` cannot expose private field `{s}` in `from` clause", .{self.interner.resolve(name)});
                                idx.* = @intCast(j);
                                ty = arena.getMono(self.autoDeref(fld.ty));
                                break;
                            } else {} else {
                                try self.err(.unresolved_name, f.span, "unknown field `{s}` in from clause", .{self.interner.resolve(name)});
                                break;
                            }
                        } else slot = types.OriginSlot.pointee(t.param_index, fields);
                    }
                }
                try slots.append(self.out.arena.allocator(), .{ .slot = slot, .disjoint = t.is_disjoint });
                if (slot == .param and pm == .ref_ty and pm.ref_ty.kind == .shared and arena.isViewKind(pm.ref_ty.inner))
                    try slots.append(self.out.arena.allocator(), .{ .slot = .{ .content = t.param_index }, .disjoint = t.is_disjoint });
            }
            bounds.from_slots = slots.items;
        }
        var assumptions: []const tir.Assumption = &.{};
        if (f.self_bounds.len != 0) {
            const self_bounds = try self.lowerGenericParams(&.{.{ .name = self.builtins.Self, .span = f.span, .bounds = f.self_bounds }});
            var props: Properties = .{};
            try self.collectProperties(f.self_bounds, &props, &.{});
            assumptions = try self.out.arena.allocator().dupe(tir.Assumption, &.{.{ .ty = subject.?, .bounds = self_bounds[0], .copy = props.copy }});
        }
        const fid: FnId = @fromBackingInt(@intCast(self.out.fns.items.len));
        try self.out.fns.append(self.gpa, .{
            .id = fid,
            .def_id = def_id,
            .name = f.name,
            .span = f.span,
            .is_pub = f.is_pub,
            .is_extern = f.is_extern,
            .is_instance_method = im != null and im.?.trait_ref != null,
            .impl_owner = owner,
            .impl_subject = subject,
            .assumptions = assumptions,
            .receiver = f.receiver,
            .generic_params = gparams,
            .param_locals = try self.out.arena.allocator().dupe(LocalId, param_locals.items),
            .param_types = try self.out.arena.allocator().dupe(MonoTypeId, param_monos),
            .ret_type = ret_ty,
            .declared_bounds = bounds,
            .body = f.body,
        });
        try self.out.def_to_fn.put(self.gpa, def_id, fid);
    }

    fn exprContainsUnsafe(self: *const Checker, eid: ast_mod.ExprId) bool {
        const S = struct {
            found: bool = false,
            fn visit(ctx: *@This(), c: *const Checker, id: ast_mod.ExprId) !void {
                if (c.ast.exprs.items[id.index()].kind == .unsafe_block) ctx.found = true;
            }
        };
        var s: S = .{};
        walkExpr(self, eid, &s, false, S.visit) catch {};
        return s.found;
    }

    fn walkExpr(c: anytype, eid: ast_mod.ExprId, ctx: anytype, comptime post: bool, comptime visit: anytype) anyerror!void {
        if (!post) try visit(ctx, c, eid);
        switch (c.ast.exprs.items[eid.index()].kind) {
            .block => |b| {
                for (b.stmts) |sid| switch (c.ast.stmts.items[sid.index()].kind) {
                    .let_stmt => |ls| if (ls.init) |ie| try walkExpr(c, ie, ctx, post, visit),
                    .expr_stmt => |es| try walkExpr(c, es.expr, ctx, post, visit),
                    .item_stmt => {},
                };
                if (b.tail) |t| try walkExpr(c, t, ctx, post, visit);
            },
            .if_expr => |ife| {
                try walkExpr(c, ife.cond, ctx, post, visit);
                try walkExpr(c, ife.then_branch, ctx, post, visit);
                if (ife.else_branch) |eb| try walkExpr(c, eb, ctx, post, visit);
            },
            .match_expr => |me| {
                try walkExpr(c, me.scrutinee, ctx, post, visit);
                for (me.arms) |arm| {
                    if (arm.guard) |g| try walkExpr(c, g, ctx, post, visit);
                    try walkExpr(c, arm.body, ctx, post, visit);
                }
            },
            .while_expr => |we| {
                try walkExpr(c, we.cond, ctx, post, visit);
                try walkExpr(c, we.body, ctx, post, visit);
            },
            .for_expr => |fe| {
                try walkExpr(c, fe.iter, ctx, post, visit);
                try walkExpr(c, fe.body, ctx, post, visit);
            },
            .range_expr => |r| {
                try walkExpr(c, r.start, ctx, post, visit);
                try walkExpr(c, r.end, ctx, post, visit);
            },
            .binary => |b| {
                try walkExpr(c, b.lhs, ctx, post, visit);
                try walkExpr(c, b.rhs, ctx, post, visit);
            },
            .index => |ix| {
                try walkExpr(c, ix.base, ctx, post, visit);
                try walkExpr(c, ix.idx, ctx, post, visit);
            },
            .call => |call| {
                try walkExpr(c, call.callee, ctx, post, visit);
                for (call.args) |a| try walkExpr(c, a, ctx, post, visit);
            },
            .method_call => |mc| {
                try walkExpr(c, mc.receiver, ctx, post, visit);
                for (mc.args) |a| try walkExpr(c, a, ctx, post, visit);
            },
            .tuple_lit, .array_lit => |es| for (es) |e| try walkExpr(c, e, ctx, post, visit),
            .array_repeat => |ar| try walkExpr(c, ar.elem, ctx, post, visit),
            .unary => |u| try walkExpr(c, u.operand, ctx, post, visit),
            .field => |f| try walkExpr(c, f.base, ctx, post, visit),
            .closure => |cl| try walkExpr(c, cl.body, ctx, post, visit),
            .unsafe_block, .loop_expr, .try_op, .become_expr => |e| try walkExpr(c, e, ctx, post, visit),
            .return_expr, .break_expr => |rv| if (rv) |e| try walkExpr(c, e, ctx, post, visit),
            .ascribe => |asc| try walkExpr(c, asc.expr, ctx, post, visit),
            else => {},
        }
        if (post) try visit(ctx, c, eid);
    }

    fn checkImplCoherence(self: *Checker) !void {
        for (self.resolved.defs.items) |d| if (d.kind == .impl_def and d.ast_item != .none) {
            const im = self.ast.items.items[d.ast_item.index()].kind.impl_decl;
            const tr = im.trait_ref orelse continue;
            const tres = self.resolved.type_res[tr.index()];
            const ref = self.ast.types.items[tr.index()].kind;
            if (ref != .named or ref.named.path.len == 0 or (tres != .builtin and !(tres == .def and self.resolved.getDef(tres.def).kind == .trait_def))) {
                if (tres != .unresolved) try self.err(.unresolved_name, im.span, "expected a trait before `for`", .{});
                continue;
            }
            if (tres == .builtin) {
                try self.err(.type_mismatch, im.span, "built-in traits cannot be implemented", .{});
                continue;
            }
            const tname = ref.named.path[ref.named.path.len - 1];
            const args = try self.lowerTypeList(ref.named.args);
            const generics = try self.lowerGenericParams(im.generic_params);
            for (self.out.trait_impls.items) |ex| if (ex.trait == tname and try self.instancesOverlap(ex, args, generics.len)) {
                try self.err(.overlapping_impl, im.span, "conflicting trait implementation for same type", .{});
                break;
            };
            try self.out.trait_impls.append(self.gpa, .{ .trait = tname, .args = args, .generics = generics, .impl_def = d.id, .span = im.span });
            const binds = try self.gpa.alloc(?MonoTypeId, generics.len);
            defer self.gpa.free(binds);
            @memset(binds, null);
            for (args) |arg| _ = self.out.type_arena.matchTarget(arg, arg, binds);
            for (binds) |binding| if (binding == null) try self.err(.type_mismatch, im.span, "unconstrained type parameter in trait implementation", .{});
        };
        for (self.out.trait_impls.items) |impl| if (self.traits.get(impl.trait)) |td| {
            const im = self.ast.items.items[self.resolved.getDef(impl.impl_def).ast_item.index()].kind.impl_decl;
            try self.checkInstanceAgainstTrait(impl.impl_def, im, td.*, impl.args);
        };
        // Default method bodies are checked once, against the trait's own signature.
        for (self.resolved.defs.items) |d| if (d.kind == .trait_def and d.ast_item != .none) {
            for (self.ast.items.items[d.ast_item.index()].kind.trait_decl.methods) |tm| if (tm.body) |body| {
                self.cur_fn_def = .none;
                self.in_unsafe = false;
                for (tm.params) |p| self.bindLocalAt(p.name, p.span.start, try self.lowerParamType(p.ty));
                self.cur_fn_ret = if (tm.ret_type) |rt| try self.lowerTypeExpr(rt) else .unit;
                try self.checkMono(body, self.cur_fn_ret);
            };
        };
    }

    /// Parameter and return types of a trait method with the trait's parameters replaced by `subst`.
    fn traitMethodSig(self: *Checker, tm: ast_mod.FnDecl, subst: []const unify_mod.SubstEntry) !struct { params: []const MonoTypeId, ret: MonoTypeId } {
        const params = try self.out.arena.allocator().alloc(MonoTypeId, tm.params.len);
        for (tm.params, params) |p, *pt| pt.* = try self.unifier.substMono(try self.lowerParamType(p.ty), subst);
        return .{ .params = params, .ret = if (tm.ret_type) |rt| try self.unifier.substMono(try self.lowerTypeExpr(rt), subst) else .unit };
    }

    fn freshSubst(self: *Checker, count: usize) ![]unify_mod.SubstEntry {
        const subst = try self.gpa.alloc(unify_mod.SubstEntry, count);
        errdefer self.gpa.free(subst);
        for (subst, 0..) |*s, i| s.* = .{ .idx = @intCast(i), .repl = try self.unifier.freshVar() };
        return subst;
    }

    fn instancesOverlap(self: *Checker, ex: tir.TraitImplInfo, args: []const MonoTypeId, count: usize) !bool {
        if (ex.args.len != args.len) return false;
        const left = try self.freshSubst(ex.generics.len);
        defer self.gpa.free(left);
        const right = try self.freshSubst(count);
        defer self.gpa.free(right);
        return self.unifyInstanceArgs(ex.args, left, args, right);
    }

    fn unifyInstanceArgs(self: *Checker, patterns: []const MonoTypeId, left: []const unify_mod.SubstEntry, args: []const MonoTypeId, right: ?[]const unify_mod.SubstEntry) !bool {
        for (patterns[0..args.len], args) |a, b| {
            const x = try self.unifier.substMono(a, left);
            const y = if (right) |r| try self.unifier.substMono(b, r) else b;
            self.unifier.unifyMono(x, y) catch |failure| switch (failure) {
                error.OutOfMemory => return failure,
                else => return false,
            };
        }
        return true;
    }

    /// An instance must define every trait method without a default body, define nothing else,
    /// and match each signature with the trait's parameters replaced by the instance's arguments.
    fn checkInstanceAgainstTrait(self: *Checker, impl_def: DefId, im: ast_mod.ImplDecl, td: ast_mod.TraitDecl, trait_args: []const MonoTypeId) !void {
        if (trait_args.len != td.generic_params.len) return self.err(.type_mismatch, im.span, "wrong number of trait arguments", .{});
        for (try self.lowerGenericParams(td.generic_params), trait_args) |gp, arg| try self.checkBounds(gp, arg, trait_args, im.span);
        for (td.methods) |tm| {
            const fi = for (self.out.fns.items) |fi| {
                if (fi.is_instance_method and fi.name == tm.name and self.resolved.getDef(fi.def_id).parent_def == impl_def) break fi;
            } else {
                if (tm.receiver == .value or tm.receiver == .mutable) try self.checkValueType(trait_args[0], im.span);
                if (tm.body == null) try self.err(.trait_not_implemented, im.span, "trait implementation is missing method `{s}`", .{self.interner.resolve(tm.name)});
                continue;
            };
            const msg = "method `{s}` does not match the trait's signature";
            const name = self.interner.resolve(tm.name);
            if (fi.receiver != tm.receiver or fi.param_types.len != tm.params.len or fi.generic_params.len - im.generic_params.len != tm.generic_params.len) {
                try self.err(.type_mismatch, fi.span, msg, .{name});
                continue;
            }
            const subst = try self.gpa.alloc(unify_mod.SubstEntry, trait_args.len + tm.generic_params.len);
            defer self.gpa.free(subst);
            for (trait_args, 0..) |ta, i| subst[i] = .{ .idx = @intCast(i), .repl = ta };
            // Method parameters are rigid and follow the outer parameters on each side.
            for (fi.generic_params[im.generic_params.len..], 0..) |gp, i| {
                const idx = trait_args.len + i;
                subst[idx] = .{ .idx = @intCast(idx), .repl = try self.addMono(.{ .type_param = .{
                    .owner = self.resolved.getDef(fi.def_id).generic_owner,
                    .index = @intCast(im.generic_params.len + i),
                    .name = gp.name,
                } }) };
            }
            for (fi.generic_params[im.generic_params.len..], try self.lowerGenericParams(tm.generic_params)) |gp, decl| {
                if (gp.callable_bound) |need| {
                    const offered = decl.callable_bound orelse {
                        try self.err(.type_mismatch, fi.span, msg, .{name});
                        continue;
                    };
                    if (@backingInt(need.kind) < @backingInt(offered.kind) or need.params.len != offered.params.len or
                        !self.out.type_arena.sameMono(need.ret, try self.unifier.substMono(offered.ret, subst)))
                    {
                        try self.err(.type_mismatch, fi.span, msg, .{name});
                    } else for (need.params, offered.params) |a, b| {
                        if (!self.out.type_arena.sameMono(a, try self.unifier.substMono(b, subst))) try self.err(.type_mismatch, fi.span, msg, .{name});
                    }
                }
                if ((gp.require_copy and !decl.require_copy) or (gp.require_escape and !decl.require_escape) or (gp.require_discard and !decl.require_discard))
                    try self.err(.type_mismatch, fi.span, msg, .{name});
                for (gp.trait_bounds) |b| {
                    for (decl.trait_bounds) |allowed| {
                        if (allowed.name != b.name or allowed.args.len != b.args.len) continue;
                        for (allowed.args, b.args) |p, q| {
                            if (!self.out.type_arena.sameMono(try self.unifier.substMono(p, subst), q)) break;
                        } else break;
                    } else try self.err(.type_mismatch, fi.span, msg, .{name});
                }
            }
            const sig = try self.traitMethodSig(tm, subst);
            var same = true;
            for (fi.param_types, sig.params) |a, b| self.unifier.unifyMono(a, b) catch {
                same = false;
            };
            self.unifier.unifyMono(fi.ret_type, sig.ret) catch {
                same = false;
            };
            if (!same) try self.err(.type_mismatch, fi.span, msg, .{name});
            // Callers through a bound assume the trait's `from`, so the instance's body is checked against it.
            if (self.traitMethodFn(td.name, tm.name)) |dfid| {
                const decl = self.out.fns.items[dfid.index()].declared_bounds;
                const inst = &self.out.fns.items[fi.id.index()];
                inst.trait_method = dfid;
                if (!inst.declared_bounds.has_from_clause) {
                    inst.declared_bounds = decl;
                } else if (decl.has_from_clause) for (inst.declared_bounds.from_slots) |e| {
                    for (decl.from_slots) |d| if (d.slot.contains(e.slot)) break else {} else {
                        try self.err(.origin_bound_violation, fi.span, "method `{s}` returns a view the trait's `from` does not allow", .{name});
                        break;
                    }
                };
            }
        }
        for (self.out.fns.items) |fi| if (fi.is_instance_method and self.resolved.getDef(fi.def_id).parent_def == impl_def) {
            for (td.methods) |tm| {
                if (tm.name == fi.name) break;
            } else try self.err(.unresolved_name, fi.span, "method `{s}` is not a member of the trait", .{self.interner.resolve(fi.name)});
        };
    }

    /// `td<args>`, or an error type when the argument count is wrong.
    fn namedChecked(self: *Checker, td: TypeDefId, args: []const MonoTypeId, span: Span) !MonoTypeId {
        if (args.len != self.out.type_arena.getTypeDef(td).generic_params.len) {
            try self.err(.type_mismatch, span, "wrong number of type arguments", .{});
            return .err_ty;
        }
        return self.addMono(.{ .named = .{ .def = td, .args = args } });
    }

    fn boundKey(tp: anytype) u64 {
        return (@as(u64, tp.owner) << 32) | tp.index;
    }

    /// Every bound declared on a type parameter.
    fn boundsOf(self: *const Checker, tp: anytype) []const ast_mod.TypeBound {
        return if (self.param_bounds.get(boundKey(tp))) |entry| entry.bounds else &.{};
    }

    // Follow supertraits with the arguments of each edge.
    fn implies(self: *Checker, bounds: anytype, name: SymbolId, wanted: []const MonoTypeId, actuals: []const MonoTypeId, path: []const SymbolId) anyerror!bool {
        for (bounds) |b| {
            const lowered = @TypeOf(b) == types.TraitBound;
            if (!lowered and (b.relaxed or b.path.len == 0)) continue;
            const trait = if (lowered) b.name else b.path[0];
            if (name == self.builtins.Eq and trait == self.builtins.Ord) return true;
            if (std.mem.indexOfScalar(SymbolId, path, trait) != null) continue;
            const td = self.traits.get(trait);
            if (trait != name and td == null) continue;
            const args = try self.gpa.alloc(MonoTypeId, b.args.len + 1);
            defer self.gpa.free(args);
            args[0] = wanted[0];
            for (b.args, args[1..]) |arg, *t| t.* = if (lowered) arg else try self.instFieldTy(actuals, try self.lowerTypeExpr(arg));
            if (trait == name and self.out.type_arena.sameTypes(args, wanted)) return true;
            const decl = td orelse continue;
            if (decl.generic_params.len != b.args.len + 1) continue;
            const next = try std.mem.concat(self.gpa, SymbolId, &.{ path, &.{trait} });
            defer self.gpa.free(next);
            if (try self.implies(decl.generic_params[0].bounds, name, wanted, args, next)) return true;
        }
        return false;
    }

    const Properties = struct { copy: bool = false, discard: bool = false, escape: bool = false, eq: bool = false, ord: bool = false };

    fn collectProperties(self: *Checker, bounds: []const ast_mod.TypeBound, props: *Properties, path: []const SymbolId) !void {
        for (bounds) |b| {
            if (b.relaxed or b.path.len == 0) continue;
            const name = b.path[0];
            if (name == self.builtins.Copy) props.copy = true;
            if (name == self.builtins.Discard) props.discard = true;
            if (name == self.builtins.Escape) props.escape = true;
            if (name == self.builtins.Ord) props.ord = true;
            if (name == self.builtins.Eq or name == self.builtins.Ord) props.eq = true;
            const td = self.traits.get(name) orelse continue;
            if (td.generic_params.len != b.args.len + 1 or std.mem.indexOfScalar(SymbolId, path, name) != null) continue;
            const next = try std.mem.concat(self.gpa, SymbolId, &.{ path, &.{name} });
            defer self.gpa.free(next);
            try self.collectProperties(td.generic_params[0].bounds, props, next);
        }
    }

    fn assumed(self: *const Checker, ty: MonoTypeId) ?tir.Assumption {
        for (self.assumptions) |a| if (self.out.type_arena.sameMono(ty, a.ty)) return a;
        return null;
    }

    /// Whether `ty` implements the trait named `trait`. Unknown and error types pass; they are reported elsewhere.
    fn satisfies(self: *Checker, ty_in: MonoTypeId, bound: types.TraitBound, actuals: []const MonoTypeId) anyerror!bool {
        const trait = bound.name;
        // Depth cap instead of cycle detection; a blanket instance bounded by its own trait recurses forever.
        if (self.alias_depth >= 16) return false;
        self.alias_depth += 1;
        defer self.alias_depth -= 1;
        const ty = self.unifier.resolveMono(ty_in);
        const args = try self.gpa.alloc(MonoTypeId, bound.args.len + 1);
        defer self.gpa.free(args);
        args[0] = ty;
        for (bound.args, args[1..]) |a, *t| t.* = try self.unifier.resolveDeep(try self.instFieldTy(actuals, a));
        const m = self.out.type_arena.getMono(ty);
        switch (m) {
            .err_ty, .type_var, .never => return true,
            .type_param => |tp| return self.implies(self.boundsOf(tp), trait, args, &.{}, &.{}),
            else => {},
        }
        // `Ord` is the comparison operators' bound and those are only defined on scalars,
        // so a user `impl Ord for T` does not count until operators dispatch to instances.
        if (trait == self.builtins.Ord) return m == .int_ty or m == .bool_ty or m == .char_ty;
        if (trait == self.builtins.Eq) return m == .int_ty or m == .bool_ty or m == .char_ty or m == .unit or m == .raw_ptr;
        if (self.assumed(ty)) |assumption| {
            if (try self.implies(assumption.bounds.trait_bounds, trait, args, &.{}, &.{})) return true;
        }
        return self.hasInstance(trait, args);
    }

    fn hasInstance(self: *Checker, trait: SymbolId, args: []const MonoTypeId) anyerror!bool {
        for (self.out.trait_impls.items) |im| if (im.trait == trait and im.args.len == args.len) {
            const subst = try self.freshSubst(im.generics.len);
            defer self.gpa.free(subst);
            if (!try self.unifyInstanceArgs(im.args, subst, args, null)) continue;
            const actuals = try self.gpa.alloc(MonoTypeId, subst.len);
            defer self.gpa.free(actuals);
            for (subst, actuals) |sub, *t| t.* = try self.unifier.resolveDeep(sub.repl);
            for (im.generics, actuals) |gp, t| {
                if (!try self.boundsHold(gp, t, actuals)) break;
            } else return true;
        };
        return false;
    }

    fn boundsHold(self: *Checker, param: types.GenericParamDef, arg: MonoTypeId, actuals: []const MonoTypeId) anyerror!bool {
        const m = self.out.type_arena.getMono(arg);
        if (m == .err_ty or m == .type_var) return true;
        const p = self.out.type_arena.propsOf(arg);
        if (!p.satisfies(param)) return false;
        if (param.callable_bound != null and m != .type_param and self.callableOf(arg) == null) return false;
        for (param.trait_bounds) |t| if (!try self.satisfies(arg, t, actuals)) return false;
        return true;
    }

    /// Checks one type argument against the bounds its parameter declares.
    fn checkBounds(self: *Checker, param: types.GenericParamDef, arg: MonoTypeId, actuals: []const MonoTypeId, span: Span) !void {
        const m = self.out.type_arena.getMono(arg);
        if (m == .err_ty or m == .type_var) return;
        const p = self.out.type_arena.propsOf(arg);
        if ((param.require_discard and !p.discard) or (param.require_escape and !p.escape)) try self.err(.trait_not_implemented, span, "type argument violates its Discard or Escape bound", .{});
        if (param.require_copy and !p.copy) {
            const assumption = self.assumed(arg);
            if (assumption == null or !assumption.?.copy) try self.err(.trait_not_implemented, span, "type argument violates its Copy bound", .{});
        }
        for (param.trait_bounds) |t| if (!try self.satisfies(arg, t, actuals)) try self.err(.trait_not_implemented, span, "type argument does not implement `{s}`", .{self.interner.resolve(t.name)});
    }

    /// Checks a type argument against a parameter's function bound: it must be callable, at least as
    /// permissive as the bound's kind, and have the bound's signature.
    fn checkCallableBound(self: *Checker, arg_in: MonoTypeId, cb: types.CallableBound, subst: []const unify_mod.SubstEntry, span: Span) !void {
        var params: []const MonoTypeId = &.{};
        var ret: MonoTypeId = .err_ty;
        var kind: types.FnTraitKind = .fn_shared;
        switch (self.out.type_arena.getMono(self.unifier.resolveMono(arg_in))) {
            .err_ty, .type_var => return,
            .fn_mono => |f| {
                params = f.params;
                ret = f.ret;
                kind = f.kind;
            },
            .closure => |c| {
                // Callers see only the bound, so the body is held to rule 37.
                self.out.type_arena.closures.items[c.id.index()].in_bound = true;
                const ci = self.out.type_arena.getClosure(c.id);
                params = ci.param_types;
                ret = ci.ret_type;
                kind = ci.kind;
            },
            else => |m| {
                const own: ?types.CallableBound = if (m == .type_param) blk: {
                    for (self.boundsOf(m.type_param)) |b| if (try self.lowerCallableBound(b)) |c| break :blk c;
                    break :blk null;
                } else null;
                const c = own orelse return self.err(.trait_not_implemented, span, "argument is not callable; it does not satisfy the parameter's function bound", .{});
                params = c.params;
                ret = c.ret;
                kind = c.kind;
            },
        }
        if (self.out.type_arena.getMono(self.unifier.resolveMono(arg_in)) == .closure)
            try self.callable_requirements.append(self.out.arena.allocator(), .{ .src = arg_in, .kind = cb.kind, .span = span })
        else if (@backingInt(kind) > @backingInt(cb.kind)) try self.err(.closure_capture_error, span, "callable argument needs more than the bound allows (`mut` or `once` where a shared function is required)", .{});
        const msg = "callable argument does not match the bound's signature";
        if (params.len != cb.params.len) return self.err(.type_mismatch, span, msg, .{});
        for (params, cb.params) |p, bp| try self.unifyOrErr(p, try self.unifier.substMono(bp, subst), .type_mismatch, span, msg);
        try self.unifyOrErr(ret, try self.unifier.substMono(cb.ret, subst), .type_mismatch, span, msg);
    }

    fn checkAllStatics(self: *Checker) !void {
        for (self.out.statics.items) |st| {
            const p = self.out.type_arena.propsOf(st.ty);
            if (!p.escape) try self.err(.escape_violation, st.span, "static `{s}` cannot store non-Escape view type", .{self.interner.resolve(st.name)});
            if (st.init) |ie| {
                switch (self.ast.exprs.items[ie.index()].kind) {
                    .int_lit, .bool_lit => {},
                    else => if (self.ast.negativeInt(ie) == null) try self.err(.unsupported_feature, st.span, "non-literal static initializers are deferred to v0.2", .{}),
                }
                try self.checkMono(ie, st.ty);
            }
        }
    }

    fn checkAllFns(self: *Checker) !void {
        for (self.out.fns.items) |fi| if (fi.body) |body| {
            self.cur_fn_ret = fi.ret_type;
            self.cur_fn_def = fi.def_id;
            self.assumptions = fi.assumptions;
            defer self.assumptions = &.{};
            self.in_unsafe = false;
            try self.checkMono(body, fi.ret_type);
            // Rule 26: a literal binding nothing settles is an error, not a silent `u32`.
            for (self.lit_vars.items) |v| switch (self.out.type_arena.getMono(self.unifier.resolveMono(v.ty))) {
                .type_var => {
                    try self.err(.type_mismatch, self.ast.exprs.items[v.init.index()].span, "nothing settles the integer type of this literal; add a type annotation", .{});
                    self.unifier.unifyMono(v.ty, .u32_ty) catch {}; // one error, no cascade
                },
                .int_ty, .err_ty => {},
                else => try self.err(.type_mismatch, self.ast.exprs.items[v.init.index()].span, "an integer literal cannot initialise a value of non-integer type", .{}),
            };
            self.lit_vars.clearRetainingCapacity();
            for (self.conversions.items) |cv| {
                const s = self.out.type_arena.getMono(self.unifier.resolveMono(cv.src));
                const d = self.out.type_arena.getMono(self.unifier.resolveMono(cv.dst));
                const span = self.ast.exprs.items[cv.eid.index()].span;
                if (s == .err_ty or d == .err_ty) continue;
                if (s != .int_ty or d != .int_ty) {
                    const name = switch (cv.kind) {
                        .widen_fn => "widen",
                        .narrow_fn => "narrow",
                        else => "wrap",
                    };
                    try self.err(.type_mismatch, span, "`{s}` converts between integer types; annotate the source and the target", .{name});
                    continue;
                }
                if (cv.kind == .widen_fn and !widens(s.int_ty, d.int_ty)) try self.err(.type_mismatch, span, "`widen` cannot convert this source to this target without losing values on every target; use `narrow` or `wrap`", .{});
            }
            self.conversions.clearRetainingCapacity();
        };
        var neg = try std.DynamicBitSetUnmanaged.initEmpty(self.gpa, self.ast.exprs.items.len);
        defer neg.deinit(self.gpa);
        for (self.ast.exprs.items) |e| if (e.kind == .unary and e.kind.unary.op == .neg and e.span.start + 1 == self.ast.exprs.items[e.kind.unary.operand.index()].span.start) neg.set(e.kind.unary.operand.index());
        // AST children precede parents. Two 64-bit operands fit in a signed 129-bit product.
        const values = try self.gpa.alloc(?i129, self.ast.exprs.items.len);
        defer self.gpa.free(values);
        @memset(values, null);
        for (self.ast.exprs.items, self.out.expr_types, 0..) |e, ty, i| {
            const m = self.out.type_arena.getMono(self.unifier.resolveMono(ty));
            if (m != .int_ty) continue;
            const it = m.int_ty;
            const limit = @as(i129, 1) << @intCast(it.bits - @as(u16, @intFromBool(it.signed)));
            const min = if (it.signed) -limit else 0;
            const v: i129 = switch (e.kind) {
                .int_lit => |n| n,
                .unary => |u| if (u.op == .neg) -(values[u.operand.index()] orelse continue) else continue,
                .binary => |b| blk: {
                    const lhs = values[b.lhs.index()] orelse continue;
                    const rhs = values[b.rhs.index()] orelse continue;
                    if ((b.op == .div or b.op == .rem) and (rhs == 0 or (lhs == min and rhs == -1))) {
                        try self.err(.type_mismatch, e.span, "invalid constant integer division", .{});
                        continue;
                    }
                    break :blk switch (b.op) {
                        .add => lhs + rhs,
                        .sub => lhs - rhs,
                        .mul => lhs * rhs,
                        .div => @divTrunc(lhs, rhs),
                        .rem => @rem(lhs, rhs),
                        else => continue,
                    };
                },
                else => continue,
            };
            if (v < min or (v >= limit and !(neg.isSet(i) and it.signed and v == limit and e.kind == .int_lit))) {
                try self.err(.type_mismatch, e.span, "integer constant exceeds its type", .{});
            } else values[i] = v;
        }
    }

    /// Every value of `a` is a value of `b` on every target (`usize` is 32 to 64 bits wide).
    fn widens(a: types.IntType, b: types.IntType) bool {
        // `usize`/`isize` have `bits = 64`; as a target they count as 32.
        const b_min: u16 = if (b.is_ptr_sized) 32 else b.bits;
        if (a.signed and !b.signed) return false;
        return if (a.signed == b.signed) b_min >= a.bits else b_min > a.bits;
    }

    fn literalFits(n: u64, ty: types.IntType) bool {
        const bits = ty.bits - @as(u16, @intFromBool(ty.signed));
        if (bits >= 64) return true;
        const limit = @as(u64, 1) << @intCast(bits);
        return n < limit;
    }

    fn lowerCallableBound(self: *Checker, b: ast_mod.TypeBound) !?types.CallableBound {
        if (b.path.len == 0 or b.fn_params == null) return null;
        const n = self.interner.resolve(b.path[0]);
        return .{ .kind = if (std.mem.eql(u8, n, "FnMut")) .fn_mut else if (std.mem.eql(u8, n, "FnOnce")) .fn_once else .fn_shared, .params = try self.lowerParamList(b.fn_params.?), .ret = if (b.fn_ret) |fr| try self.lowerTypeExpr(fr) else .unit };
    }

    fn lowerGenericParams(self: *Checker, params: []const ast_mod.GenericParam) ![]const types.GenericParamDef {
        if (params.len == 0) return &.{};
        const list = try self.gpa.alloc(types.GenericParamDef, params.len);
        defer self.gpa.free(list);
        for (params, 0..) |gp, i| {
            var def: types.GenericParamDef = .{ .name = gp.name };
            var traits: std.ArrayList(types.TraitBound) = .empty;
            defer traits.deinit(self.gpa);
            for (gp.bounds) |b| if (b.path.len > 0) {
                const bn = b.path[0];
                const trait = self.traits.get(bn);
                if (try self.lowerCallableBound(b)) |cb| {
                    def.callable_bound = cb;
                } else if (b.relaxed) {
                    if (bn == self.builtins.Discard) def.require_discard = false;
                    if (bn == self.builtins.Escape) def.require_escape = false;
                } else if (bn == self.builtins.Copy) {
                    def.require_copy = true;
                } else if (bn == self.builtins.Ord or bn == self.builtins.Eq or trait != null) {
                    const arity = if (trait) |td| td.generic_params.len else 1;
                    if (b.args.len + 1 != arity) try self.err(.type_mismatch, b.span, "wrong number of trait bound arguments", .{});
                    try traits.append(self.gpa, .{ .name = b.path[0], .args = try self.lowerTypeList(b.args) });
                } else if (bn != self.builtins.Discard and bn != self.builtins.Escape) try self.err(.unresolved_name, gp.span, "unknown trait `{s}` in bound", .{self.interner.resolve(bn)});
            };
            // Rule 24: an arrow-bounded variable is not Escape unless `+ Escape` is written.
            if (def.callable_bound != null) def.require_escape = for (gp.bounds) |b| (if (!b.relaxed and b.path.len > 0 and b.path[0] == self.builtins.Escape) break true) else false;
            def.trait_bounds = try self.out.type_arena.dupeSlice(types.TraitBound, traits.items);
            list[i] = def;
        }
        return self.out.type_arena.dupeSlice(types.GenericParamDef, list);
    }

    fn lowerCallableBoundsMono(self: *Checker, bounds: []const ast_mod.TypeBound, callable: types.CallableKind) anyerror!MonoTypeId {
        const escape = for (bounds) |b| (if (!b.relaxed and b.path.len > 0 and b.path[0] == self.builtins.Escape) break true) else false;
        for (bounds) |b| if (try self.lowerCallableBound(b)) |cb| return self.addMono(.{ .fn_mono = .{ .kind = cb.kind, .callable = callable, .escape = escape, .params = cb.params, .ret = cb.ret } });
        unreachable; // The parser requires an arrow in erased callable types.
    }

    fn lowerParamType(self: *Checker, tid: ast_mod.TypeExprId) anyerror!MonoTypeId {
        const k = self.ast.types.items[tid.index()].kind;
        if (k == .ref_ty and k.ref_ty.kind == .out) return self.addRef(.out, try self.lowerTypeExpr(k.ref_ty.inner));
        return self.lowerTypeExpr(tid);
    }

    fn lowerTypeList(self: *Checker, tids: []const ast_mod.TypeExprId) anyerror![]const MonoTypeId {
        const list = try self.gpa.alloc(MonoTypeId, tids.len);
        defer self.gpa.free(list);
        for (tids, 0..) |t, i| list[i] = try self.lowerTypeExpr(t);
        return self.out.type_arena.dupeSlice(MonoTypeId, list);
    }

    fn lowerParamList(self: *Checker, tids: []const ast_mod.TypeExprId) anyerror![]const MonoTypeId {
        const list = try self.gpa.alloc(MonoTypeId, tids.len);
        defer self.gpa.free(list);
        for (tids, 0..) |t, i| list[i] = try self.lowerParamType(t);
        return self.out.type_arena.dupeSlice(MonoTypeId, list);
    }

    fn lowerTypeParam(self: *Checker, tp: @FieldType(resolve.Res, "type_param")) !MonoTypeId {
        const key = boundKey(tp);
        if (self.param_bounds.get(key)) |entry| return entry.ty;
        var props: Properties = .{};
        try self.collectProperties(tp.bounds, &props, &.{});
        var linear = false;
        var non_escape = false;
        for (tp.bounds) |b| {
            if (b.fn_params != null) non_escape = true;
            if (!b.relaxed or b.path.len == 0) continue;
            if (b.path[0] == self.builtins.Discard) linear = true;
            if (b.path[0] == self.builtins.Escape) non_escape = true;
        }
        const ty = try self.addMono(.{ .type_param = .{
            .owner = tp.owner,
            .index = tp.index,
            .name = tp.name,
            .allow_linear = linear and !props.discard,
            .allow_non_escape = non_escape and !props.escape,
            .copy = props.copy,
        } });
        try self.param_bounds.put(self.gpa, key, .{ .bounds = tp.bounds, .ty = ty, .props = props });
        return ty;
    }

    fn lowerSelf(self: *Checker, binding: @FieldType(resolve.Res, "self_type")) anyerror!MonoTypeId {
        const params = binding.args orelse return self.lowerTypeExpr(binding.target);
        const owner = self.resolved.type_res[binding.target.index()].def;
        const args = try self.out.arena.allocator().alloc(MonoTypeId, params.len);
        const original = self.ast.types.items[binding.target.index()].kind.named.args;
        for (params, original, args) |param, tid, *arg| arg.* = if (param == .type_param) try self.lowerTypeParam(param.type_param) else try self.lowerTypeExpr(tid);
        return self.namedChecked(self.out.def_to_typedef.get(owner).?, args, self.ast.types.items[binding.target.index()].span);
    }

    fn lowerTypeExpr(self: *Checker, tid: ast_mod.TypeExprId) anyerror!MonoTypeId {
        return switch (self.ast.types.items[tid.index()].kind) {
            .unit => .unit,
            .never => .never,
            .int_arg => .err_ty,
            .erased_fn => |bs| self.lowerCallableBoundsMono(bs, .fn_ptr),
            // Rule 32: an arrow is a bound, never a type of its own.
            .impl_trait => blk: {
                try self.err(.type_mismatch, self.ast.types.items[tid.index()].span, "a bare arrow is a bound, not a type (rule 32); use a type parameter `<f: a -> b>`, `fn (a -> b)` or `dyn (a -> b)`", .{});
                break :blk .err_ty;
            },
            .dyn_trait => |dt| self.lowerCallableBoundsMono(dt.bounds, .dyn_fn),
            .ref_ty => |r| self.addRef(switch (r.kind) {
                .shared => .shared,
                .exclusive => .exclusive,
                .out => {
                    try self.err(.type_mismatch, self.ast.types.items[tid.index()].span, "`&out` is only allowed on parameters (rule 21)", .{});
                    return .err_ty;
                },
            }, try self.lowerTypeExpr(r.inner)),
            .raw_ptr => |p| self.addMono(.{ .raw_ptr = .{ .is_mut = p.is_mut, .inner = try self.lowerTypeExpr(p.inner) } }),
            .slice => |s| self.addMono(.{ .slice = try self.lowerTypeExpr(s) }),
            .array => |a| self.addMono(.{ .array = .{ .elem = try self.lowerTypeExpr(a.elem), .len = if (self.ast.exprs.items[a.len.index()].kind == .int_lit) self.ast.exprs.items[a.len.index()].kind.int_lit else 0 } }),
            .tuple => |es| self.addMono(.{ .tuple = try self.lowerTypeList(es) }),
            .fn_ptr => |fp| self.addMono(.{ .fn_mono = .{ .kind = .fn_shared, .callable = .fn_ptr, .params = try self.lowerParamList(fp.params), .ret = if (fp.ret) |r| try self.lowerTypeExpr(r) else .unit } }),
            .named => |n| blk: {
                const args = try self.lowerTypeList(n.args);
                break :blk switch (self.resolved.type_res[tid.index()]) {
                    .primitive_bool => .bool_ty,
                    .primitive_char => .char_ty,
                    .primitive_str => .str_ty,
                    .primitive_int => |sym| if (types.IntType.parseName(self.interner.resolve(sym))) |it| try self.addMono(.{ .int_ty = it }) else .err_ty,
                    .type_param => |tp| try self.lowerTypeParam(tp),
                    .self_type => |binding| try self.lowerSelf(binding),
                    .def => |did| if (self.out.def_to_typedef.get(did)) |td| try self.namedChecked(td, args, self.ast.types.items[tid.index()].span) else tr: {
                        const di = self.resolved.getDef(did);
                        const span = self.ast.types.items[tid.index()].span;
                        if (di.kind == .type_alias_def and di.ast_item != .none) {
                            const ta = self.ast.items.items[di.ast_item.index()].kind.type_alias;
                            // Depth cap instead of a visited set; aliases nested deeper than 16 are reported as cyclic.
                            if (self.alias_depth >= 16 or args.len != ta.generic_params.len) {
                                try self.err(.type_mismatch, span, "alias `{s}` is cyclic or has the wrong number of type arguments", .{self.interner.resolve(di.name)});
                                break :tr .err_ty;
                            }
                            self.alias_depth += 1;
                            defer self.alias_depth -= 1;
                            break :tr try self.instFieldTy(args, try self.lowerTypeExpr(ta.target));
                        }
                        try self.err(.unresolved_name, span, "`{s}` is not a type", .{self.interner.resolve(di.name)});
                        break :tr .err_ty;
                    },
                    .builtin => |bk| if (self.bdef(bk) != .none) try self.namedChecked(self.bdef(bk), args, self.ast.types.items[tid.index()].span) else tr: {
                        try self.err(.unresolved_name, self.ast.types.items[tid.index()].span, "builtin `{s}` is not a type", .{@tagName(bk)});
                        break :tr .err_ty;
                    },
                    else => .err_ty,
                };
            },
        };
    }

    fn checkClosure(self: *Checker, eid: ast_mod.ExprId, cl: anytype, expected_fn: ?@FieldType(types.MonoType, "fn_mono")) anyerror!MonoTypeId {
        const pmonos = try self.gpa.alloc(MonoTypeId, cl.params.len);
        defer self.gpa.free(pmonos);
        for (cl.params, 0..) |cp, i| {
            pmonos[i] = if (cp.ty) |ct| try self.lowerParamType(ct) else if (expected_fn != null and i < expected_fn.?.params.len) expected_fn.?.params[i] else try self.unifier.freshVar();
            try self.bindPatternType(cp.pattern, pmonos[i]);
            try self.checkIrrefutable(cp.pattern, pmonos[i]);
        }
        // The body is its own return and loop context: `return` targets the closure, `break` cannot leave it.
        const outer_ret = self.cur_fn_ret;
        const outer_loops = self.loops;
        const ret = if (expected_fn) |ef| ef.ret else try self.unifier.freshVar();
        self.loops = .empty;
        self.cur_fn_ret = ret;
        defer {
            self.loops.deinit(self.gpa);
            self.loops = outer_loops;
            self.cur_fn_ret = outer_ret;
        }
        try self.checkMono(cl.body, self.cur_fn_ret);
        return self.analyzeClosure(eid, cl, pmonos, self.unifier.resolveMono(self.cur_fn_ret));
    }

    fn checkMono(self: *Checker, eid: ast_mod.ExprId, expected_in: MonoTypeId) anyerror!void {
        const expr = self.ast.exprs.items[eid.index()];
        const may_borrow = !self.no_implicit_borrow;
        self.no_implicit_borrow = false;
        const expected = self.unifier.resolveMono(expected_in);
        const exp_ty = self.out.type_arena.getMono(expected);
        if (exp_ty == .int_ty) self.contextualizeLiterals(eid, expected);
        if (expr.kind == .unary and expr.kind.unary.op == .ref_mut and exp_ty == .ref_ty and exp_ty.ref_ty.kind == .exclusive) {
            const ei = self.out.type_arena.getMono(self.unifier.resolveMono(exp_ty.ref_ty.inner));
            if (ei == .ref_ty and ei.ref_ty.kind == .exclusive) self.direct_mut_borrow = eid;
        }
        // Element literals take the expected element type: `v: [usize; 2] = [0, 0]`.
        if (expr.kind == .array_lit and exp_ty == .array) for (expr.kind.array_lit) |e| {
            if (self.out.type_arena.getMono(exp_ty.array.elem) == .int_ty) self.contextualizeLiterals(e, exp_ty.array.elem);
        };
        if (expr.kind == .array_repeat and exp_ty == .array and self.out.type_arena.getMono(exp_ty.array.elem) == .int_ty) self.contextualizeLiterals(expr.kind.array_repeat.elem, exp_ty.array.elem);
        if (expr.kind == .tuple_lit and exp_ty == .tuple and exp_ty.tuple.len == expr.kind.tuple_lit.len) for (expr.kind.tuple_lit, exp_ty.tuple) |e, t| {
            if (self.out.type_arena.getMono(t) == .int_ty) self.contextualizeLiterals(e, t);
        };
        if (expr.kind == .closure and exp_ty == .fn_mono) {
            const ct = try self.checkClosure(eid, expr.kind.closure, exp_ty.fn_mono);
            if (!try self.coerceCallable(eid, ct, expected)) try self.err(.closure_capture_error, expr.span, "closure capture mode does not satisfy expected function type", .{});
            return;
        }
        if (expr.kind == .int_lit and exp_ty == .int_ty) {
            self.out.expr_types[eid.index()] = expected;
            return;
        }
        if (expr.kind == .call or expr.kind == .method_call) self.result_hint = if (exp_ty == .ref_ty) exp_ty.ref_ty.inner else expected;
        const actual = try self.inferMono(eid);
        try self.matchArgument(eid, actual, expected, may_borrow);
    }

    fn matchArgument(self: *Checker, eid: ast_mod.ExprId, actual: MonoTypeId, expected: MonoTypeId, may_borrow: bool) !void {
        const expr = self.ast.exprs.items[eid.index()];
        const exp_ty = self.out.type_arena.getMono(expected);
        if (actual == .err_ty or expected == .err_ty or actual == .never) return;
        if (try self.coerceCallable(eid, actual, expected)) return;
        if (may_borrow and exp_ty == .ref_ty and exp_ty.ref_ty.kind == .shared) {
            const act_ty = self.out.type_arena.getMono(actual);
            // `take(c)` for a `&dyn` parameter borrows `c`, then converts the view.
            if (self.callableOf(actual) != null and self.out.type_arena.getMono(self.unifier.resolveMono(exp_ty.ref_ty.inner)) == .fn_mono) {
                const r = try self.addRef(.shared, actual);
                if (try self.coerceCallable(eid, r, expected)) return self.out.implicit_borrows.put(self.gpa, eid, r);
            }
            // Grammar rule 2: whether to borrow is decided by the argument's own outermost type, so it must be known.
            if (act_ty == .type_var) return self.err(.type_mismatch, expr.span, "type annotation needed: cannot decide whether to borrow this argument", .{});
            if (act_ty == .ref_ty and act_ty.ref_ty.kind == .exclusive) {
                self.unifier.unifyMono(act_ty.ref_ty.inner, exp_ty.ref_ty.inner) catch return self.err(.type_mismatch, expr.span, "type mismatch in expression", .{});
                return self.out.implicit_borrows.put(self.gpa, eid, expected);
            }
            if (act_ty != .ref_ty) if (self.unifier.unifyMono(actual, exp_ty.ref_ty.inner)) |_| return self.out.implicit_borrows.put(self.gpa, eid, expected) else |_| {};
        }
        // `&[T; N]` passes as `&[T]` (and `&mut` as `&mut`); the view keeps pointing at the array.
        if (exp_ty == .ref_ty and exp_ty.ref_ty.kind != .out) {
            const act_ty = self.out.type_arena.getMono(actual);
            if (act_ty == .ref_ty and act_ty.ref_ty.kind == exp_ty.ref_ty.kind) {
                const ai = self.out.type_arena.getMono(act_ty.ref_ty.inner);
                const ei = self.out.type_arena.getMono(exp_ty.ref_ty.inner);
                if (ai == .array and ei == .slice) return self.unifyOrErr(ai.array.elem, ei.slice, .type_mismatch, expr.span, "type mismatch in expression");
            }
        }
        try self.unifyOrErr(actual, expected, .type_mismatch, expr.span, "type mismatch in expression");
    }

    const CallableSig = struct { kind: types.FnTraitKind, params: []const MonoTypeId, ret: MonoTypeId, captures: bool, discard: bool, escape: bool };

    /// The signature of a value that can be converted to a `fn` pointer or `dyn`: a closure or a `fn` pointer.
    fn callableOf(self: *const Checker, ty_in: MonoTypeId) ?CallableSig {
        const ty = self.unifier.resolveMono(ty_in);
        const p = self.out.type_arena.propsOf(ty);
        return switch (self.out.type_arena.getMono(ty)) {
            .closure => |c| blk: {
                const ci = self.out.type_arena.getClosure(c.id);
                break :blk .{ .kind = ci.kind, .params = ci.param_types, .ret = ci.ret_type, .captures = ci.capture_types.len > 0, .discard = p.discard, .escape = p.escape };
            },
            .fn_mono => |f| if (f.callable == .fn_ptr and !f.is_unsafe) .{ .kind = f.kind, .params = f.params, .ret = f.ret, .captures = false, .discard = true, .escape = true } else null,
            else => null,
        };
    }

    /// Records the conversion of `actual` to `expected` when one applies: a captureless closure to `fn (..)`,
    /// or `&C`/`&mut C`/`Box<C>` to the same pointer to `dyn (..)` (rules 36, 39). False when none applies.
    fn coerceCallable(self: *Checker, eid: ast_mod.ExprId, actual_in: MonoTypeId, expected_in: MonoTypeId) !bool {
        const arena = &self.out.type_arena;
        const actual = self.unifier.resolveMono(actual_in);
        const expected = self.unifier.resolveMono(expected_in);
        const am = arena.getMono(actual);
        const em = arena.getMono(expected);
        const span = self.ast.exprs.items[eid.index()].span;
        var src: MonoTypeId = actual;
        var target: @FieldType(types.MonoType, "fn_mono") = undefined;
        if (em == .fn_mono and em.fn_mono.callable == .fn_ptr and am == .closure) {
            target = em.fn_mono;
        } else if (em == .ref_ty and am == .ref_ty and em.ref_ty.kind == am.ref_ty.kind and arena.getMono(self.unifier.resolveMono(em.ref_ty.inner)) == .fn_mono) {
            target = arena.getMono(self.unifier.resolveMono(em.ref_ty.inner)).fn_mono;
            src = am.ref_ty.inner;
        } else if (em == .named and am == .named and em.named.def == am.named.def and arena.getTypeDef(em.named.def).builtin == .box_ty and em.named.args.len == 1 and am.named.args.len == 1 and arena.getMono(self.unifier.resolveMono(em.named.args[0])) == .fn_mono) {
            target = arena.getMono(self.unifier.resolveMono(em.named.args[0])).fn_mono;
            src = am.named.args[0];
        } else return false;
        if (target.callable != .dyn_fn and em != .fn_mono) return false;
        const sig = self.callableOf(src) orelse return false;
        if (target.callable == .fn_ptr and sig.captures) {
            try self.err(.closure_capture_error, span, "only a closure that captures nothing converts to a `fn` pointer", .{});
            return true;
        }
        try self.callable_requirements.append(self.out.arena.allocator(), .{ .src = src, .kind = target.kind, .dyn = target.callable == .dyn_fn, .escape = target.callable == .dyn_fn and target.escape, .span = span });
        const msg = "callable does not match the expected signature";
        if (sig.params.len != target.params.len) {
            try self.err(.type_mismatch, span, msg, .{});
            return true;
        }
        for (sig.params, target.params) |a, b| try self.unifyOrErr(a, b, .type_mismatch, span, msg);
        try self.unifyOrErr(sig.ret, target.ret, .type_mismatch, span, msg);
        if (arena.getMono(self.unifier.resolveMono(src)) == .closure and target.callable == .dyn_fn) arena.closures.items[arena.getMono(self.unifier.resolveMono(src)).closure.id.index()].in_bound = true;
        try self.out.coercions.put(self.gpa, eid, expected);
        return true;
    }

    fn exprName(self: *const Checker, eid: ast_mod.ExprId) []const u8 {
        return switch (self.ast.exprs.items[eid.index()].kind) {
            .path => |segs| if (segs.len > 0) self.interner.resolve(segs[segs.len - 1]) else "v",
            else => "v",
        };
    }

    fn intOrVar(self: *const Checker, t: MonoTypeId) bool {
        const m = self.out.type_arena.getMono(self.unifier.resolveMono(t));
        return m == .int_ty or m == .type_var;
    }

    /// An expression whose integer type comes only from its literals (`0`, `if c { 1 } else { 2 }`, `3 * 4`).
    fn literalOnly(self: *const Checker, eid: ast_mod.ExprId) bool {
        return switch (self.ast.exprs.items[eid.index()].kind) {
            .int_lit => true,
            .unary => |u| u.op == .neg and self.literalOnly(u.operand),
            .binary => |b| switch (b.op) {
                .add, .sub, .mul, .div, .rem, .add_wrap, .sub_wrap, .mul_wrap, .add_sat, .sub_sat, .bit_and, .bit_or, .bit_xor => self.literalOnly(b.lhs) and self.literalOnly(b.rhs),
                else => false,
            },
            .if_expr => |e| self.literalOnly(e.then_branch) and (if (e.else_branch) |o| self.literalOnly(o) else false),
            .block => |b| b.stmts.len == 0 and (if (b.tail) |t| self.literalOnly(t) else false),
            else => false,
        };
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
                if (e.else_branch) |o| self.contextualizeLiterals(o, ty);
            },
            .match_expr => |m| for (m.arms) |arm| self.contextualizeLiterals(arm.body, ty),
            .block => |b| if (b.tail) |t| self.contextualizeLiterals(t, ty),
            else => {},
        }
    }

    fn inferMono(self: *Checker, eid: ast_mod.ExprId) anyerror!MonoTypeId {
        const allowed_out = self.out_use == eid;
        const res = self.unifier.resolveMono(try self.inferMonoInner(eid));
        if (!allowed_out and self.out.type_arena.passModeOf(res) == .out_view) try self.err(.type_mismatch, self.ast.exprs.items[eid.index()].span, "out views can only be dereferenced or forwarded to out parameters", .{});
        self.out.expr_types[eid.index()] = res;
        return res;
    }

    const BinderKinds = struct { shared: bool = false, exclusive: bool = false, owning_move: ?Span = null };

    fn binderKinds(self: *const Checker, pid: ast_mod.PatternId, k: *BinderKinds) void {
        const pat = self.ast.patterns.items[pid.index()];
        switch (pat.kind) {
            .borrow => |b| if (b.exclusive) {
                k.exclusive = true;
            } else {
                k.shared = true;
            },
            .ident => if (self.resolved.pat_res[pid.index()] == .local) {
                if (!self.out.type_arena.isCopy(self.out.local_types[self.resolved.pat_res[pid.index()].local.index()])) k.owning_move = k.owning_move orelse pat.span;
            },
            .tuple => |es| for (es) |e| self.binderKinds(e, k),
            .variant_tuple => |vt| for (vt.elems) |e| self.binderKinds(e, k),
            .struct_pat => |sp| for (sp.fields) |f| if (f.pattern) |sub| self.binderKinds(sub, k),
            else => {},
        }
    }

    /// Rule 10/11: `&mut x` needs a writable scrutinee, and a pattern may not mix `&`/`&mut`
    /// binders with binders that move a non-Copy component out.
    fn checkBorrowBinders(self: *Checker, pid: ast_mod.PatternId, scrutinee: ast_mod.ExprId, iterator: bool) !void {
        var k: BinderKinds = .{};
        self.binderKinds(pid, &k);
        if (k.exclusive and !(if (iterator) self.writableBase(scrutinee) else self.writablePlace(scrutinee))) try self.err(.borrow_conflict, self.ast.patterns.items[pid.index()].span, "a `&mut` binder requires a writable place to match on", .{});
        if ((k.shared or k.exclusive) and k.owning_move != null) try self.err(.type_mismatch, k.owning_move.?, "a pattern cannot mix `&`/`&mut` binders with a binder that moves a non-Copy value", .{});
    }

    fn writablePlace(self: *Checker, eid: ast_mod.ExprId) bool {
        return switch (self.ast.exprs.items[eid.index()].kind) {
            .path => self.resolved.expr_res[eid.index()] == .local and self.resolved.getLocal(self.resolved.expr_res[eid.index()].local).is_mut,
            .unary => |u| u.op == .deref and self.writableBase(u.operand),
            .field => |f| self.writableAutoBase(f.base),
            .index => |ix| self.writableAutoBase(ix.base),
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

    fn autoCrossesShared(self: *Checker, eid: ast_mod.ExprId) bool {
        return self.autoDerefPath(self.out.expr_types[eid.index()]).shared;
    }

    fn writableAutoBase(self: *Checker, eid: ast_mod.ExprId) bool {
        return !self.autoCrossesShared(eid) and self.writableBase(eid);
    }

    fn crossesSharedView(self: *Checker, eid: ast_mod.ExprId) bool {
        const base_e = switch (self.ast.exprs.items[eid.index()].kind) {
            .unary => |u| if (u.op == .deref) u.operand else return false,
            .field => |f| f.base,
            .index => |ix| ix.base,
            else => return false,
        };
        if (self.ast.exprs.items[eid.index()].kind != .unary) return self.autoCrossesShared(base_e) or self.crossesSharedView(base_e);
        const ty = self.out.type_arena.getMono(self.unifier.resolveMono(self.out.expr_types[base_e.index()]));
        return (ty == .ref_ty and ty.ref_ty.kind == .shared) or self.crossesSharedView(base_e);
    }

    /// Reports a use of `ty` that its type does not support and returns `err_ty`.
    /// Silent if `ty` is already an error; a still-unknown type asks for an annotation instead.
    fn notAFmt(self: *Checker, ty: MonoTypeId, span: Span, comptime msg: []const u8, args: anytype) !MonoTypeId {
        switch (self.out.type_arena.getMono(self.unifier.resolveMono(ty))) {
            .err_ty => {},
            .type_var => try self.err(.type_mismatch, span, "type annotation needed before this use", .{}),
            else => try self.err(.type_mismatch, span, msg, args),
        }
        return .err_ty;
    }
    fn notA(self: *Checker, ty: MonoTypeId, span: Span, comptime msg: []const u8) !MonoTypeId {
        return self.notAFmt(ty, span, msg, .{});
    }

    /// Element type of an array or slice.
    fn elemTypeOf(self: *const Checker, ty: MonoTypeId) ?MonoTypeId {
        return switch (self.out.type_arena.getMono(self.unifier.resolveMono(ty))) {
            .slice => |el| el,
            .array => |ar| ar.elem,
            else => null,
        };
    }

    /// A type definition's field type with the definition's parameters replaced by `args`.
    fn instFieldTy(self: *Checker, args: []const MonoTypeId, fty: MonoTypeId) !MonoTypeId {
        if (args.len == 0) return fty;
        const sub = try self.gpa.alloc(unify_mod.SubstEntry, args.len);
        defer self.gpa.free(sub);
        for (args, 0..) |a, i| sub[i] = .{ .idx = @intCast(i), .repl = a };
        return self.unifier.substMono(fty, sub);
    }

    /// Checks constructor arguments against the instantiated field types of `nt`.
    /// A labeled argument matches its field by name, an unlabeled one by position.
    fn checkCtorArgs(self: *Checker, nt: MonoTypeId, flds: []const types.FieldDef, names: []const ?SymbolId, vals: []const ast_mod.ExprId, span: Span) anyerror!void {
        const targs = self.out.type_arena.getMono(nt).named.args;
        const seen = try self.gpa.alloc(bool, flds.len);
        defer self.gpa.free(seen);
        @memset(seen, false);
        for (vals, names, 0..) |v, name, pos| {
            if ((name == null) != (names[0] == null))
                try self.err(.type_mismatch, span, "cannot mix named and positional constructor arguments", .{});
            const fi: ?usize = if (name) |nm| for (flds, 0..) |fd, j| {
                if (fd.name == nm) break j;
            } else null else if (pos < flds.len) pos else null;
            if (fi == null or seen[fi.?]) {
                try self.err(.type_mismatch, self.ast.exprs.items[v.index()].span, "constructor argument does not match a field, or initialises one twice", .{});
                _ = try self.inferMono(v);
                continue;
            }
            seen[fi.?] = true;
            self.no_implicit_borrow = self.out.type_arena.getMono(flds[fi.?].ty) != .ref_ty;
            try self.checkMono(v, try self.instFieldTy(targs, flds[fi.?].ty));
        }
        for (seen, flds) |ok, fd| if (!ok) {
            if (fd.name == .empty) return self.err(.type_mismatch, span, "wrong constructor field count", .{});
            try self.err(.type_mismatch, span, "missing field `{s}`", .{self.interner.resolve(fd.name)});
        };
    }

    fn freshNamed(self: *Checker, td_id: TypeDefId, explicit: []const ast_mod.TypeExprId) anyerror!MonoTypeId {
        const args = try self.gpa.alloc(MonoTypeId, self.out.type_arena.getTypeDef(td_id).generic_params.len);
        defer self.gpa.free(args);
        if (explicit.len != 0 and explicit.len != args.len) try self.err(.type_mismatch, self.ast.types.items[explicit[0].index()].span, "wrong number of type arguments", .{});
        for (0..args.len) |i| args[i] = if (i < explicit.len) try self.lowerTypeExpr(explicit[i]) else try self.unifier.freshVar();
        return self.addNamed(td_id, args);
    }

    fn forElement(self: *Checker, iter: ast_mod.ExprId, span: Span) !MonoTypeId {
        const kind = self.ast.exprs.items[iter.index()].kind;
        if (kind == .range_expr) {
            const r = kind.range_expr;
            const first_literal = self.ast.exprs.items[r.start.index()].kind == .int_lit or self.ast.negativeInt(r.start) != null;
            const last_literal = self.ast.exprs.items[r.end.index()].kind == .int_lit;
            const reverse = first_literal and !last_literal;
            const ty = self.unifier.resolveMono(try self.inferMono(if (reverse) r.end else r.start));
            if (!self.intOrVar(ty)) return self.notA(ty, span, "a range requires integer endpoints");
            try self.checkMono(if (reverse) r.start else r.end, ty);
            return ty;
        }
        const ty = self.unifier.resolveMono(try self.inferMono(iter));
        const m = self.out.type_arena.getMono(ty);
        if (m == .ref_ty and m.ref_ty.kind != .out) {
            if (self.elemTypeOf(m.ref_ty.inner)) |elem| return self.addRef(m.ref_ty.kind, elem);
        }
        return self.notA(ty, span, "`for` requires a borrowed array, borrowed slice or integer range");
    }

    fn inferPath(self: *Checker, eid: ast_mod.ExprId, span: Span) !MonoTypeId {
        return switch (self.resolved.expr_res[eid.index()]) {
            .local => |lid| self.unifier.resolveMono(self.out.local_types[lid.index()]),
            .def => |did| blk: {
                if (self.out.def_to_static.get(did)) |sid| break :blk self.out.getStatic(sid).ty;
                if (self.out.def_to_fn.get(did)) |fid| {
                    // A named function as a value is a `fn` pointer (rule 39); a generic one is
                    // instantiated here, its type arguments inferred like a call's.
                    const f = self.out.getFn(fid);
                    if (f.generic_params.len == 0 and f.assumptions.len == 0) break :blk try self.addMono(.{ .fn_mono = .{ .is_unsafe = f.is_extern, .params = f.param_types, .ret = f.ret_type } });
                    const subst = try self.gpa.alloc(unify_mod.SubstEntry, f.generic_params.len);
                    defer self.gpa.free(subst);
                    const ta = try self.out.arena.allocator().alloc(MonoTypeId, subst.len);
                    for (subst, ta, 0..) |*s, *a, i| {
                        a.* = try self.unifier.freshVar();
                        s.* = .{ .idx = @intCast(i), .repl = a.* };
                    }
                    try self.out.call_type_args.put(self.gpa, eid, .{ .callee = fid, .args = ta, .assumptions = self.assumptions });
                    const ps = try self.out.arena.allocator().alloc(MonoTypeId, f.param_types.len);
                    for (f.param_types, ps) |p, *q| q.* = try self.unifier.substMono(p, subst);
                    break :blk try self.addMono(.{ .fn_mono = .{ .is_unsafe = f.is_extern, .params = ps, .ret = try self.unifier.substMono(f.ret_type, subst) } });
                }
                const di = self.resolved.getDef(did);
                if (di.kind == .variant_def and di.parent_def != .none) if (self.out.def_to_typedef.get(di.parent_def)) |td| {
                    if (self.out.type_arena.getTypeDef(td).variants[di.sub_index].fields.len != 0) try self.err(.type_mismatch, span, "variant `{s}` requires its payload", .{self.interner.resolve(di.name)});
                    break :blk self.selfPath(eid) orelse try self.freshNamed(td, &.{});
                };
                try self.err(.type_mismatch, span, "`{s}` is not a value", .{self.interner.resolve(di.name)});
                break :blk .err_ty;
            },
            .builtin => |bk| if (bk == .none_ctor) self.selfPath(eid) orelse try self.freshNamed(self.bdef(.option_ty), &.{}) else tr: {
                try self.err(.type_mismatch, span, "builtin `{s}` is not a value", .{@tagName(bk)});
                break :tr .err_ty;
            },
            else => .err_ty,
        };
    }

    fn selfPath(self: *const Checker, eid: ast_mod.ExprId) ?MonoTypeId {
        const kind = self.ast.exprs.items[eid.index()].kind;
        if (kind != .path or kind.path.len == 0 or kind.path[0] != self.builtins.Self) return null;
        return self.out.getFn(self.out.def_to_fn.get(self.cur_fn_def) orelse return null).impl_subject;
    }

    fn inferMonoInner(self: *Checker, eid: ast_mod.ExprId) anyerror!MonoTypeId {
        const expr = self.ast.exprs.items[eid.index()];
        const hint = self.result_hint;
        self.result_hint = null;
        return switch (expr.kind) {
            .multi_index, .range_expr, .float_lit => blk: {
                try self.err(.unsupported_feature, expr.span, "type checking for {s} is not implemented", .{@tagName(expr.kind)});
                break :blk .err_ty;
            },
            .int_lit => if (self.out.expr_types[eid.index()] == .unit) .u32_ty else self.out.expr_types[eid.index()],
            .bool_lit => .bool_ty,
            .char_lit => .char_ty,
            .unit_lit => .unit,
            .continue_expr => blk: {
                if (self.loops.items.len == 0) try self.err(.syntax_error, expr.span, "`continue` outside a loop", .{});
                break :blk .never;
            },
            .string_lit => try self.addRef(.shared, .str_ty),
            .path => try self.inferPath(eid, expr.span),
            .unary => |u| blk: {
                if (u.op == .deref and self.ast.exprs.items[u.operand.index()].kind == .path) self.out_use = u.operand;
                if (self.ast.negativeInt(eid) != null and self.out.expr_types[u.operand.index()] == .unit) self.out.expr_types[u.operand.index()] = .i32_ty;
                const inner = self.unifier.resolveMono(try self.inferMono(u.operand));
                const im = self.out.type_arena.getMono(inner);
                if (u.op == .ref_mut and im == .ref_ty and im.ref_ty.kind == .exclusive and self.direct_mut_borrow != eid) {
                    if (!self.writableBase(u.operand)) try self.err(.borrow_conflict, expr.span, "cannot reborrow exclusively through a shared view", .{});
                    try self.out.mut_reborrow_exprs.put(self.gpa, eid, {});
                    break :blk inner;
                }
                if ((u.op == .ref_mut or u.op == .ref_out) and !self.writablePlace(u.operand)) try self.err(.borrow_conflict, expr.span, "exclusive borrow requires a writable place", .{});
                if (inner != .err_ty and ((u.op == .not and im != .bool_ty) or (u.op == .neg and (im != .int_ty or !im.int_ty.signed)))) try self.err(.type_mismatch, expr.span, "invalid operand for {s}", .{@tagName(u.op)});
                break :blk switch (u.op) {
                    .neg => inner,
                    .not => .bool_ty,
                    .ref_shared => try self.addRef(.shared, inner),
                    .ref_mut => try self.addRef(.exclusive, inner),
                    .ref_out => try self.addRef(.out, inner),
                    .deref => switch (im) {
                        .ref_ty => |r| r.inner,
                        .raw_ptr => |p| blk2: {
                            if (!self.in_unsafe) try self.err(.unsafe_required, expr.span, "dereferencing raw pointer requires `unsafe` block", .{});
                            break :blk2 p.inner;
                        },
                        .named => |n| blk2: {
                            if (self.out.type_arena.getTypeDef(n.def).builtin == .box_ty and n.args.len >= 1) {
                                break :blk2 n.args[0];
                            }
                            break :blk2 try self.notA(inner, expr.span, "cannot dereference a value that is not a view, pointer or `Box`");
                        },
                        else => try self.notA(inner, expr.span, "cannot dereference a value that is not a view, pointer or `Box`"),
                    },
                };
            },
            .binary => |b| blk: {
                if (b.op == .assign and self.ast.exprs.items[b.lhs.index()].kind == .path) self.out_use = b.lhs;
                var rlt = self.unifier.resolveMono(try self.inferMono(b.lhs));
                const out_dest = b.op == .assign and self.out.type_arena.passModeOf(rlt) == .out_view;
                if (out_dest) self.out_use = b.rhs;
                if (self.intOrVar(rlt) and self.ast.exprs.items[b.lhs.index()].kind != .int_lit) self.contextualizeLiterals(b.rhs, rlt);
                var rrt = self.unifier.resolveMono(try self.inferMono(b.rhs));
                if (out_dest and self.out.type_arena.passModeOf(rrt) == .out_view) {
                    try self.err(.out_param_uninit, expr.span, "cannot rebind an out parameter", .{});
                    break :blk .unit;
                }
                // A literal binding's open type is fixed by the integer on the other side.
                if (b.op != .assign and b.op != .log_and and b.op != .log_or and b.op != .shl and b.op != .shr and self.intOrVar(rlt) and self.intOrVar(rrt) and
                    (self.out.type_arena.getMono(rlt) == .type_var or self.out.type_arena.getMono(rrt) == .type_var))
                {
                    if (self.ast.exprs.items[b.lhs.index()].kind == .int_lit) self.out.expr_types[b.lhs.index()] = rrt;
                    if (self.ast.exprs.items[b.rhs.index()].kind == .int_lit) self.out.expr_types[b.rhs.index()] = rlt;
                    self.unifier.unifyMono(rlt, rrt) catch {};
                    rlt = self.unifier.resolveMono(rlt);
                    rrt = self.unifier.resolveMono(rrt);
                }
                if (self.ast.negativeInt(b.lhs) != null and self.ast.exprs.items[b.rhs.index()].kind != .int_lit and self.out.type_arena.getMono(rrt) == .int_ty) {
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
                const ok = switch (b.op) {
                    .log_and, .log_or => left == .bool_ty and right == .bool_ty,
                    .assign => true,
                    .eq, .ne, .lt, .le, .gt, .ge => cmp: {
                        self.unifier.unifyMono(rlt, rrt) catch break :cmp false;
                        // Comparison is defined on scalars; a type parameter needs `Eq` for `==`/`!=` and `Ord` for the rest.
                        const ordered = b.op != .eq and b.op != .ne;
                        const comparable = switch (self.out.type_arena.getMono(self.unifier.resolveMono(rlt))) {
                            .int_ty, .char_ty, .bool_ty, .err_ty, .never, .type_var => true,
                            .unit, .raw_ptr => !ordered,
                            .type_param => |tp| bound_cmp: {
                                const props = (self.param_bounds.get(boundKey(tp)) orelse break :bound_cmp false).props;
                                break :bound_cmp if (ordered) props.ord else props.eq;
                            },
                            else => false,
                        };
                        if (!comparable) try self.err(.trait_not_implemented, expr.span, "operand type does not support {s}; a type parameter needs an `{s}` bound", .{ @tagName(b.op), if (ordered) "Ord" else "Eq" });
                        break :cmp true;
                    },
                    else => (left == .int_ty and right == .int_ty and left.int_ty.eql(right.int_ty)) or (left == .type_var and rlt == rrt),
                };
                if (!ok and rlt != .err_ty and rrt != .err_ty) try self.err(.type_mismatch, expr.span, "invalid operand types for {s}", .{@tagName(b.op)});
                break :blk switch (b.op) {
                    .eq, .ne, .lt, .le, .gt, .ge, .log_and, .log_or => .bool_ty,
                    .assign, .add_assign, .sub_assign, .mul_assign, .div_assign, .rem_assign => blk2: {
                        // `o := 7` with `o: &out u32` (or `&mut`): the store goes through the view.
                        if (left == .ref_ty and left.ref_ty.kind != .shared and right != .ref_ty and rrt != .err_ty) {
                            if (self.unifier.unifyMono(left.ref_ty.inner, rrt)) |_| {
                                try self.err(.type_mismatch, expr.span, "cannot assign to the view itself; write `*{s} := ...` to store through it", .{self.exprName(b.lhs)});
                                break :blk2 .unit;
                            } else |_| {}
                        }
                        if (!self.writablePlace(b.lhs)) try self.err(.borrow_conflict, expr.span, "assignment requires a writable place", .{});
                        if (rrt != .never) try self.unifyOrErr(rlt, rrt, .type_mismatch, expr.span, "assignment type mismatch");
                        break :blk2 .unit;
                    },
                    else => rlt,
                };
            },
            .try_op => |inner| blk: {
                const oty = self.unifier.resolveMono(try self.inferMono(inner));
                const om = self.out.type_arena.getMono(oty);
                const bk: types.BuiltinTypeKind = if (om == .named) self.out.type_arena.getTypeDef(om.named.def).builtin else .none;
                const want: usize = if (bk == .option_ty) 1 else 2;
                if ((bk != .option_ty and bk != .result_ty) or om.named.args.len != want) break :blk try self.notA(oty, expr.span, "`?` requires an `Option` or `Result` operand");
                // The enclosing function must return the same carrier; for `Result` the error types must agree.
                const rm = self.out.type_arena.getMono(self.unifier.resolveMono(self.cur_fn_ret));
                if (rm == .type_var) {
                    // An inferred lambda result may have a different success payload.
                    const args = [_]MonoTypeId{ try self.unifier.freshVar(), if (bk == .result_ty) om.named.args[1] else .unit };
                    try self.unifyOrErr(self.cur_fn_ret, try self.addNamed(om.named.def, args[0..want]), .type_mismatch, expr.span, "incompatible return type for `?`");
                } else if (rm != .named or rm.named.def != om.named.def or rm.named.args.len != want) {
                    try self.err(.type_mismatch, expr.span, "`?` requires the enclosing function to return the same `Option` or `Result`", .{});
                } else if (bk == .result_ty) try self.unifyOrErr(om.named.args[1], rm.named.args[1], .type_mismatch, expr.span, "`?` error type differs from the function's error type");
                break :blk om.named.args[0];
            },
            .field => |f| blk: {
                if (self.resolved.expr_res[eid.index()] == .def) break :blk try self.inferPath(eid, expr.span);
                if (self.ast.exprs.items[f.base.index()].kind == .path) self.out_use = f.base;
                const s = self.out.type_arena.getMono(self.autoDeref(try self.inferMono(f.base)));
                if (s == .named) for (self.out.type_arena.getTypeDef(s.named.def).fields) |fd| if (fd.name == f.name) break :blk try self.instFieldTy(s.named.args, fd.ty);
                break :blk try self.notAFmt(self.autoDeref(self.out.expr_types[f.base.index()]), expr.span, "unknown field `{s}`", .{self.interner.resolve(f.name)});
            },
            .index => |ix| blk: {
                if (self.ast.exprs.items[ix.base.index()].kind == .path) self.out_use = ix.base;
                const bty = self.autoDeref(try self.inferMono(ix.base));
                if (self.ast.exprs.items[ix.idx.index()].kind == .int_lit) self.out.expr_types[ix.idx.index()] = .usize_ty;
                const ity = try self.inferMono(ix.idx);
                if (self.out.type_arena.getMono(ity) == .type_var) self.unifier.unifyMono(ity, .usize_ty) catch {};
                if (ity != .err_ty and !self.intOrVar(ity)) try self.err(.type_mismatch, expr.span, "index must be an integer", .{});
                break :blk if (self.elemTypeOf(bty)) |el| el else try self.notA(bty, expr.span, "cannot index a value that is not an array or slice");
            },
            .call => |c| if (self.selfPath(c.callee)) |ty| blk: {
                const actual = try self.inferCall(eid, c, ty);
                try self.matchArgument(eid, actual, ty, true);
                break :blk ty;
            } else try self.inferCall(eid, c, hint),
            .method_call => |mc| try self.inferMethodCall(eid, mc, hint),
            .tuple_lit => |es| blk: {
                const ts = try self.gpa.alloc(MonoTypeId, es.len);
                defer self.gpa.free(ts);
                for (es, 0..) |e, i| ts[i] = try self.inferMono(e);
                break :blk try self.addMono(.{ .tuple = try self.out.type_arena.dupeSlice(MonoTypeId, ts) });
            },
            .array_repeat => |ar| blk: {
                const lk = self.ast.exprs.items[ar.len.index()].kind;
                if (lk != .int_lit) try self.err(.type_mismatch, self.ast.exprs.items[ar.len.index()].span, "the length of `[x; N]` must be an integer literal", .{});
                const et = try self.inferMono(ar.elem);
                const rt = self.unifier.resolveMono(et);
                if (self.out.type_arena.getMono(rt) != .type_var and !self.out.type_arena.isCopy(rt)) try self.err(.type_mismatch, expr.span, "the element of `[x; N]` must be Copy", .{});
                break :blk try self.addMono(.{ .array = .{ .elem = et, .len = if (lk == .int_lit) lk.int_lit else 0 } });
            },
            .array_lit => |es| blk: {
                const et = if (es.len > 0) try self.inferMono(es[0]) else try self.unifier.freshVar();
                if (es.len > 0) for (es[1..]) |e| try self.checkMono(e, et);
                break :blk try self.addMono(.{ .array = .{ .elem = et, .len = es.len } });
            },
            .block => |blk_e| blk: {
                for (blk_e.stmts) |sid| switch (self.ast.stmts.items[sid.index()].kind) {
                    .let_stmt => |ls| {
                        var bty = if (ls.ty) |t| try self.lowerTypeExpr(t) else try self.unifier.freshVar();
                        if (ls.init) |ie| {
                            const ik = self.ast.exprs.items[ie.index()].kind;
                            const lit_array = (ik == .array_lit and ik.array_lit.len > 0 and for (ik.array_lit) |e| (if (!self.literalOnly(e)) break false) else true) or
                                (ik == .array_repeat and self.literalOnly(ik.array_repeat.elem));
                            if (ls.ty != null) try self.checkMono(ie, bty) else if (self.literalOnly(ie) or lit_array) {
                                if (ik == .array_repeat) {
                                    self.contextualizeLiterals(ik.array_repeat.elem, bty);
                                } else if (lit_array) {
                                    for (ik.array_lit) |e| self.contextualizeLiterals(e, bty);
                                } else self.contextualizeLiterals(ie, bty);
                                try self.lit_vars.append(self.out.arena.allocator(), .{ .ty = bty, .init = ie });
                                bty = try self.inferMono(ie);
                            } else bty = try self.inferMono(ie);
                        }
                        if (self.out.type_arena.passModeOf(self.unifier.resolveMono(bty)) == .out_view)
                            try self.err(.type_mismatch, self.ast.patterns.items[ls.pattern.index()].span, "cannot bind an `&out` parameter to a local (rule 21)", .{});
                        try self.bindPatternType(ls.pattern, self.unifier.resolveMono(bty));
                        if (ls.init) |ie| try self.checkBorrowBinders(ls.pattern, ie, false);
                        try self.checkIrrefutable(ls.pattern, bty);
                    },
                    .expr_stmt => |es| _ = try self.inferMono(es.expr),
                    .item_stmt => {},
                };
                break :blk if (blk_e.tail) |t| try self.inferMono(t) else .unit;
            },
            .unsafe_block => |b| blk: {
                const p = self.in_unsafe;
                self.in_unsafe = true;
                defer self.in_unsafe = p;
                break :blk try self.inferMono(b);
            },
            .if_expr => |ife| blk: {
                const cond = try self.inferMono(ife.cond);
                if (cond != .never) try self.unifyOrErr(cond, .bool_ty, .type_mismatch, expr.span, "`if` condition must be `bool`");
                const tt = try self.inferMono(ife.then_branch);
                if (ife.else_branch) |eb| {
                    if (self.out.type_arena.getMono(tt) == .int_ty) self.contextualizeLiterals(eb, tt);
                    var et = try self.inferMono(eb);
                    if (self.out.type_arena.getMono(et) == .int_ty and tt != et and self.literalOnly(ife.then_branch)) {
                        self.contextualizeLiterals(ife.then_branch, et);
                        const tt2 = try self.inferMono(ife.then_branch);
                        if (tt2 == et) break :blk et;
                        et = try self.inferMono(eb);
                    }
                    if (tt == .never) break :blk et;
                    if (et == .never) break :blk tt;
                    try self.unifyOrErr(tt, et, .type_mismatch, expr.span, "`if` and `else` branch types do not match");
                    break :blk self.unifier.resolveMono(tt);
                }
                break :blk .unit;
            },
            .match_expr => |me| blk: {
                const scr = self.unifier.resolveMono(try self.inferMono(me.scrutinee));
                var res = try self.unifier.freshVar();
                var all_diverge = me.arms.len > 0;
                for (me.arms) |arm| {
                    try self.bindPatternType(arm.pattern, scr);
                    try self.checkBorrowBinders(arm.pattern, me.scrutinee, false);
                    if (arm.guard) |g| try self.checkMono(g, .bool_ty);
                    const bt = try self.inferMono(arm.body);
                    if (bt != .never) {
                        all_diverge = false;
                        try self.unifyOrErr(res, bt, .type_mismatch, arm.span, "`match` arm type mismatch");
                        res = self.unifier.resolveMono(res);
                    }
                }
                try self.checkMatchExhaustiveness(expr.span, scr, me.arms);
                for (me.arms) |arm| if (arm.guard != null) {
                    try self.out.guard_refs.put(self.gpa, eid, try self.addMono(.{ .ref_ty = .{ .kind = .shared, .inner = scr } }));
                    break;
                };
                // Every arm leaves (`continue`, `break`, `return`): the match itself never yields.
                break :blk if (all_diverge) .never else res;
            },
            .while_expr => |we| blk: {
                try self.checkMono(we.cond, .bool_ty);
                try self.loops.append(self.gpa, .{ .break_ty = null });
                defer _ = self.loops.pop();
                _ = try self.inferMono(we.body);
                break :blk .unit;
            },
            .loop_expr => |body| blk: {
                try self.loops.append(self.gpa, .{ .break_ty = try self.unifier.freshVar() });
                _ = try self.inferMono(body);
                const lp = self.loops.pop().?;
                // A loop without `break` never completes; otherwise its value is what `break` carries.
                break :blk if (lp.saw_break) self.unifier.resolveMono(lp.break_ty.?) else .never;
            },
            .for_expr => |fe| blk: {
                const elem = try self.forElement(fe.iter, expr.span);
                try self.out.for_elements.put(self.gpa, eid, elem);
                try self.bindPatternType(fe.pattern, elem);
                try self.checkIrrefutable(fe.pattern, elem);
                try self.checkBorrowBinders(fe.pattern, fe.iter, true);
                try self.loops.append(self.gpa, .{ .break_ty = null });
                defer _ = self.loops.pop();
                try self.checkMono(fe.body, .unit);
                break :blk .unit;
            },
            .closure => |cl| try self.checkClosure(eid, cl, null),
            .return_expr => |rv| blk: {
                if (rv) |e| try self.checkMono(e, self.cur_fn_ret) else if (self.cur_fn_ret != .unit) try self.err(.type_mismatch, expr.span, "return requires a value", .{});
                break :blk .never;
            },
            .break_expr => |bv| blk: {
                if (self.loops.items.len == 0) {
                    try self.err(.syntax_error, expr.span, "`break` outside a loop", .{});
                    if (bv) |e| _ = try self.inferMono(e);
                    break :blk .never;
                }
                const lp = &self.loops.items[self.loops.items.len - 1];
                lp.saw_break = true;
                if (lp.break_ty) |bt| {
                    if (bv) |e| try self.checkMono(e, bt) else try self.unifyOrErr(bt, .unit, .type_mismatch, expr.span, "`break` without a value in a loop that yields one");
                } else if (bv) |e| {
                    _ = try self.inferMono(e);
                    try self.err(.type_mismatch, expr.span, "only `loop` can `break` with a value", .{});
                }
                break :blk .never;
            },
            .become_expr => |be| blk: {
                try self.unifyOrErr(try self.inferMono(be), self.cur_fn_ret, .type_mismatch, expr.span, "`become` tail call return type mismatch");
                // Rule 40: the target is a function known statically or a `fn` pointer, never a closure,
                // a `dyn` or a value whose type is only bounded by an arrow.
                if (self.out.method_targets.get(be)) |target| {
                    const method = self.out.getFn(target.id);
                    if (method.is_extern and method.body == null) try self.err(.type_mismatch, expr.span, "become requires a function body", .{});
                } else if (self.ast.exprs.items[be.index()].kind == .call) {
                    const callee = self.ast.exprs.items[be.index()].kind.call.callee;
                    const named = self.resolved.expr_res[callee.index()] == .def and self.out.def_to_fn.get(self.resolved.expr_res[callee.index()].def) != null;
                    if (named) {
                        const target = self.out.getFn(self.out.def_to_fn.get(self.resolved.expr_res[callee.index()].def).?);
                        if (target.is_extern and target.body == null) try self.err(.type_mismatch, expr.span, "become requires a function body", .{});
                    }
                    const cm = self.out.type_arena.getMono(self.unifier.resolveMono(self.out.expr_types[callee.index()]));
                    if (!named and (cm != .fn_mono or cm.fn_mono.callable != .fn_ptr) and cm != .err_ty) try self.err(.type_mismatch, expr.span, "`become` can only call a named function or a `fn` pointer (rule 40)", .{});
                }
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
        for (args) |a| if (self.ast.exprs.items[a.index()].argument_label != null) try self.err(.invalid_named_argument, self.ast.exprs.items[a.index()].span, "named arguments are only allowed in struct or variant constructors", .{});
    }

    const Receiver = struct { ty: MonoTypeId, writable: bool, overloaded: bool, prepared: ?[]const unify_mod.SubstEntry };

    fn callSubst(self: *Checker, f: *const tir.TypedFnInfo, explicit: []const ast_mod.TypeExprId, hint: ?MonoTypeId, span: Span) ![]unify_mod.SubstEntry {
        const subst = try self.gpa.alloc(unify_mod.SubstEntry, f.generic_params.len);
        errdefer self.gpa.free(subst);
        if (explicit.len > 0 and explicit.len != f.generic_params.len) try self.err(.type_mismatch, span, "wrong number of explicit type arguments", .{});
        for (0..f.generic_params.len) |i| subst[i] = .{ .idx = @intCast(i), .repl = if (i < explicit.len) try self.lowerTypeExpr(explicit[i]) else try self.unifier.freshVar() };
        // A known result type fixes type arguments before the arguments are checked (`a: u64 = id(40)`).
        // Not through a view: whether an argument is implicitly borrowed must not depend on the expected result.
        if (hint) |h| if (subst.len != 0 and self.out.type_arena.getMono(self.unifier.resolveMono(h)) != .ref_ty) {
            const rt = try self.unifier.substMono(f.ret_type, subst);
            if (self.out.type_arena.getMono(rt) != .ref_ty) self.unifier.unifyMono(rt, h) catch {};
        };
        return subst;
    }

    fn checkCallArgs(self: *Checker, f: *const tir.TypedFnInfo, subst: []const unify_mod.SubstEntry, args: []const ast_mod.ExprId, offset: usize, span: Span) anyerror!void {
        for (args, 0..) |a, i| if (i + offset < f.param_types.len) {
            // Only a parameter declared `&T` borrows its argument implicitly, never one that became a view by instantiation.
            const decl = self.out.type_arena.getMono(f.param_types[i + offset]);
            // A closure passed for a parameter with a function bound takes its parameter and result types from the bound.
            if (decl == .type_param and decl.type_param.index < f.generic_params.len and self.ast.exprs.items[a.index()].kind == .closure) if (f.generic_params[decl.type_param.index].callable_bound) |cb| {
                const ps = try self.out.arena.allocator().alloc(MonoTypeId, cb.params.len);
                for (ps, cb.params) |*p, bp| p.* = try self.unifier.substMono(bp, subst);
                const ct = try self.checkClosure(a, self.ast.exprs.items[a.index()].kind.closure, .{ .kind = cb.kind, .params = ps, .ret = try self.unifier.substMono(cb.ret, subst) });
                self.out.expr_types[a.index()] = ct;
                try self.unifyOrErr(subst[decl.type_param.index].repl, ct, .type_mismatch, span, "closure argument conflicts with another use of the same type parameter");
                continue;
            };
            if (decl == .type_param and (self.ast.exprs.items[a.index()].kind == .int_lit or (offset == 1 and self.literalOnly(a)))) {
                const t = self.unifier.resolveMono(subst[decl.type_param.index].repl);
                if (self.out.type_arena.getMono(t) == .type_var) {
                    self.contextualizeLiterals(a, t);
                    try self.lit_vars.append(self.out.arena.allocator(), .{ .ty = t, .init = a });
                }
            }
            self.no_implicit_borrow = decl != .ref_ty;
            try self.checkMutArgument(a, f.param_types[i + offset]);
            try self.checkMono(a, try self.unifier.substMono(f.param_types[i + offset], subst));
        } else {
            _ = try self.inferMono(a);
        };
    }

    fn checkDirectCall(self: *Checker, eid: ast_mod.ExprId, fid: FnId, explicit: []const ast_mod.TypeExprId, args: []const ast_mod.ExprId, recv_opt: ?Receiver, hint: ?MonoTypeId, span: Span) anyerror!MonoTypeId {
        const f = self.out.getFn(fid);
        if (f.is_extern and !self.in_unsafe) try self.err(.unsafe_required, span, "calling unsafe or extern function `{s}` requires `unsafe` block", .{self.interner.resolve(f.name)});
        const prepared = if (recv_opt) |rv| rv.prepared else null;
        const subst = prepared orelse try self.callSubst(f, explicit, hint, span);
        defer if (prepared == null) self.gpa.free(subst);
        const kind = self.ast.exprs.items[eid.index()].kind;
        if (kind == .method_call and recv_opt == null) {
            if (self.selfPath(kind.method_call.receiver)) |subject|
                try self.unifyOrErr(subject, try self.unifier.substMono(f.impl_subject.?, subst), .type_mismatch, span, "Self type mismatch");
        }
        if (subst.len != 0 or f.assumptions.len != 0) {
            const ta = try self.out.arena.allocator().alloc(MonoTypeId, subst.len);
            for (subst, ta) |s, *a| a.* = s.repl;
            try self.out.call_type_args.put(self.gpa, eid, .{ .callee = fid, .args = ta, .assumptions = self.assumptions });
        }
        const offset: usize = @intFromBool(recv_opt != null);
        if (args.len + offset != f.param_types.len) try self.err(.type_mismatch, span, "wrong function argument count", .{});
        if (recv_opt) |rv| {
            if (f.param_types.len > 0) {
                const exp_recv = try self.unifier.substMono(f.param_types[0], subst);
                const exp_ty = self.out.type_arena.getMono(f.param_types[0]);
                if (exp_ty == .ref_ty and exp_ty.ref_ty.kind != .out) {
                    if (exp_ty.ref_ty.kind == .exclusive and !rv.writable) try self.err(.borrow_conflict, span, "mutating method call requires a writable receiver", .{});
                    try self.out.receiver_borrows.put(self.gpa, eid, exp_recv);
                    try self.unifyOrErr(rv.ty, self.out.type_arena.getMono(exp_recv).ref_ty.inner, .type_mismatch, span, "method receiver type mismatch");
                } else try self.unifyOrErr(rv.ty, exp_recv, .type_mismatch, span, "method receiver type mismatch");
            }
        }
        if (recv_opt != null and recv_opt.?.overloaded) {
            // Overloads share the argument types but each has its own parameter types.
            for (args, f.param_types[1..]) |a, pt| {
                try self.checkMutArgument(a, pt);
                const expected = self.unifier.resolveMono(try self.unifier.substMono(pt, subst));
                try self.matchArgument(a, self.unifier.resolveMono(self.out.expr_types[a.index()]), expected, self.out.type_arena.getMono(pt) == .ref_ty);
            }
        } else if (prepared == null) {
            try self.checkCallArgs(f, subst, args, offset, span);
        }
        for (f.generic_params, subst) |gp, s| if (gp.callable_bound) |cb| try self.checkCallableBound(s.repl, cb, subst, span);
        return self.unifier.resolveMono(try self.unifier.substMono(f.ret_type, subst));
    }

    fn inferMethodCall(self: *Checker, eid: ast_mod.ExprId, mc: anytype, hint: ?MonoTypeId) anyerror!MonoTypeId {
        const span = self.ast.exprs.items[eid.index()].span;
        try self.rejectNamedArgs(mc.args);
        const res = self.resolved.expr_res[eid.index()];
        if (res == .def) return self.checkDirectCall(eid, self.out.def_to_fn.get(res.def).?, mc.type_args, mc.args, null, hint, span);
        const recv_ty = self.unifier.resolveMono(try self.inferMono(mc.receiver));
        const mname = self.interner.resolve(mc.method);
        const arena = &self.out.type_arena;
        var layer = try self.unifier.resolveDeep(recv_ty);
        const no_method = "no method `{s}` for the receiver type (annotate the receiver if its type is not yet known)";
        var len_error: ?[]const u8 = null;
        // Decide from the static shape before lookup, even in a generic body.
        if (std.mem.eql(u8, mname, "len")) {
            var peeled = layer;
            while (arena.receiverDerefInner(peeled)) |inner| peeled = inner;
            const plain = mc.args.len == 0 and mc.type_args.len == 0;
            switch (arena.getMono(peeled)) {
                .str_ty, .slice, .array => {
                    if (mc.type_args.len != 0) {
                        len_error = "builtin `len` takes no type arguments";
                    } else if (mc.args.len != 0) {
                        len_error = "`len` takes no arguments";
                    } else return .usize_ty;
                },
                .type_var => if (plain) {
                    try self.err(.type_mismatch, span, no_method, .{mname});
                    return .err_ty;
                },
                else => {},
            }
        }
        // Instance methods implement a declaration. Only the declaration is a call candidate.
        var declared = false;
        var candidates: usize = 0;
        var multi: ?FnId = null;
        for (self.out.fns.items) |f| {
            if (f.is_instance_method or f.receiver == .none or f.name != mc.method) continue;
            declared = true;
            if (f.param_types.len == mc.args.len + 1) {
                if (f.dispatch and self.resolvedTrait(f).generic_params.len > 1) multi = f.id;
                candidates += 1;
            }
        }
        if (declared and candidates == 0) {
            for (mc.args) |a| _ = try self.inferMono(a);
            try self.err(.type_mismatch, span, "{s}", .{len_error orelse "wrong function argument count"});
            return .err_ty;
        }
        // Only a multi-parameter predicate needs argument types before receiver selection.
        var prepared: ?[]const unify_mod.SubstEntry = null;
        defer if (prepared) |subst| self.gpa.free(subst);
        const overloaded = multi != null and candidates > 1;
        if (multi != null and !overloaded and arena.autoDerefInner(layer) != null) {
            const f = self.out.getFn(multi.?);
            prepared = try self.callSubst(f, mc.type_args, hint, span);
            try self.checkCallArgs(f, prepared.?, mc.args, 1, span);
        } else if (overloaded) {
            for (mc.args) |a| {
                if (self.literalOnly(a)) {
                    const ty = try self.unifier.freshVar();
                    self.contextualizeLiterals(a, ty);
                    try self.lit_vars.append(self.out.arena.allocator(), .{ .ty = ty, .init = a });
                }
                _ = try self.inferMono(a);
            }
        }
        var depth: usize = 0;
        var shared = false;
        var boxed = false;
        while (true) : (depth += 1) {
            const m = arena.getMono(layer);
            const inner = arena.receiverDerefInner(layer);
            const recv = Receiver{ .overloaded = overloaded, .prepared = prepared, .ty = layer, .writable = if (depth == 0) self.writablePlace(mc.receiver) else !shared and self.writableBase(mc.receiver) };
            var matched: ?FnId = null;
            for (self.out.fns.items) |f| {
                if (f.is_instance_method or f.receiver == .none or f.name != mc.method) continue;
                const first = arena.getMono(f.param_types[0]);
                const borrow = first == .ref_ty and first.ref_ty.kind != .out;
                if (!borrow and (boxed or (depth != 0 and !arena.isCopy(layer)))) continue;
                // I1 forbids specialization, so the owner alone identifies an inherent receiver.
                if (f.impl_owner) |owner| {
                    if (m != .named or m.named.def != owner) continue;
                } else if (inner != null or candidates > 1 or f.param_types.len != mc.args.len + 1) {
                    if (!try self.traitCandidate(f, mc, recv, span)) continue;
                }
                if (matched != null) {
                    try self.err(.type_mismatch, span, "ambiguous method `{s}` for this receiver", .{mname});
                    return .err_ty;
                }
                matched = f.id;
            }
            if (matched) |fid| {
                if (self.out.getFn(fid).param_types.len != mc.args.len + 1) {
                    try self.err(.type_mismatch, span, "wrong function argument count", .{});
                    return .err_ty;
                }
                try self.out.method_targets.put(self.gpa, eid, .{ .id = fid, .derefs = depth });
                return self.checkDirectCall(eid, fid, mc.type_args, mc.args, recv, hint, span);
            }
            layer = inner orelse break;
            shared = shared or (m == .ref_ty and m.ref_ty.kind == .shared);
            boxed = boxed or m == .named;
        }
        if (prepared == null and !overloaded) for (mc.args) |a| {
            _ = try self.inferMono(a);
        };
        if (len_error) |message| {
            try self.err(.type_mismatch, span, "{s}", .{message});
            return .err_ty;
        }
        if (!declared) for (self.out.fns.items) |f| {
            if (f.name == mc.method and self.resolved.getDef(f.def_id).kind == .fn_def) {
                try self.err(.unresolved_name, span, "free function `{s}` has no receiver; use `{s}(x)`", .{ mname, mname });
                return .err_ty;
            }
        };
        if (recv_ty != .err_ty) try self.err(if (arena.getMono(layer) == .type_var) .type_mismatch else .unresolved_name, span, no_method, .{mname});
        return .err_ty;
    }

    fn resolvedTrait(self: *const Checker, f: tir.TypedFnInfo) ast_mod.TraitDecl {
        const parent = self.resolved.getDef(self.resolved.getDef(f.def_id).parent_def);
        return self.ast.items.items[parent.ast_item.index()].kind.trait_decl;
    }

    /// Only the instance predicate participates in lookup. Its unifications are speculative.
    fn traitCandidate(self: *Checker, f: tir.TypedFnInfo, mc: anytype, recv: Receiver, span: Span) anyerror!bool {
        const src = self.out;
        const td = self.resolvedTrait(f);
        // An impl body can assume a trait for Self even without a concrete instance.
        if (src.type_arena.getMono(recv.ty) != .type_param and self.assumed(recv.ty) == null) {
            for (src.trait_impls.items) |im| {
                if (im.trait == td.name) break;
            } else return false;
        }
        var scratch = std.heap.ArenaAllocator.init(self.gpa);
        defer scratch.deinit();
        const a = scratch.allocator();
        var out = TypedModule{
            .arena = std.heap.ArenaAllocator.init(a),
            .type_arena = .{
                .slice_arena = std.heap.ArenaAllocator.init(a),
                .monos = try src.type_arena.monos.clone(a),
                .closures = try src.type_arena.closures.clone(a),
                .type_defs = src.type_arena.type_defs,
            },
            .expr_types = src.expr_types,
            .local_types = src.local_types,
            .fns = src.fns,
            .statics = src.statics,
            .trait_impls = src.trait_impls,
            .def_to_fn = src.def_to_fn,
            .def_to_static = src.def_to_static,
            .def_to_typedef = src.def_to_typedef,
            .builtins = src.builtins,
        };
        var diags: base.DiagnosticBag = .{};
        var trial = self.*;
        trial.gpa = a;
        trial.out = &out;
        trial.diags = &diags;
        trial.unifier = Unifier.init(a, &out.type_arena);
        trial.unifier.vars = try self.unifier.vars.clone(a);
        trial.wf_seen = .empty;
        trial.lit_vars = .empty;
        trial.conversions = .empty;
        trial.callable_requirements = .empty;
        trial.param_bounds = try self.param_bounds.clone(a);
        const n = td.generic_params.len;
        const args = try a.alloc(MonoTypeId, n - 1);
        if (n > 1) {
            const subst = recv.prepared orelse try trial.callSubst(&f, mc.type_args, null, span);
            if (recv.overloaded) {
                for (mc.args, 0..) |arg, i| {
                    if (i + 1 >= f.param_types.len) break;
                    const pt = f.param_types[i + 1];
                    const expected = try trial.unifier.substMono(pt, subst);
                    try trial.matchArgument(arg, trial.unifier.resolveMono(src.expr_types[arg.index()]), expected, out.type_arena.getMono(pt) == .ref_ty);
                }
            }
            for (args, subst[1..n]) |*arg, sub| arg.* = try trial.unifier.resolveDeep(sub.repl);
        }
        if (!try trial.satisfies(recv.ty, .{ .name = td.name, .args = args }, &.{})) return false;
        for (self.lit_vars.items) |v| if (self.intOrVar(v.ty) and !trial.intOrVar(v.ty)) return false;
        return true;
    }

    /// The declaration of `method` in the trait named `trait`.
    fn traitMethodFn(self: *const Checker, trait: SymbolId, method: SymbolId) ?FnId {
        for (self.out.fns.items) |fi| if (fi.dispatch and fi.name == method and self.resolved.getDef(self.resolved.getDef(fi.def_id).parent_def).name == trait) return fi.id;
        return null;
    }

    /// A builtin taking one positional argument: reports and infers the arguments otherwise.
    fn oneArg(self: *Checker, args: anytype, span: Span, msg: []const u8) !bool {
        try self.rejectNamedArgs(args);
        if (args.len == 1) return true;
        for (args) |a| _ = try self.inferMono(a);
        try self.err(.type_mismatch, span, "{s}", .{msg});
        return false;
    }

    fn inferCall(self: *Checker, eid: ast_mod.ExprId, c: anytype, hint: ?MonoTypeId) anyerror!MonoTypeId {
        const span = self.ast.exprs.items[eid.index()].span;
        switch (self.resolved.expr_res[c.callee.index()]) {
            .builtin => |bk| switch (bk) {
                .box_new_fn => {
                    if (!try self.oneArg(c.args, span, "`box` expects exactly one argument")) return .err_ty;
                    const inner = try self.inferMono(c.args[0]);
                    if (!self.out.type_arena.propsOf(inner).escape) try self.err(.escape_violation, span, "Box element must satisfy Escape", .{});
                    return self.addNamed(self.bdef(.box_ty), &.{inner});
                },
                .bytes_fn => {
                    if (!try self.oneArg(c.args, span, "`bytes` expects exactly one `&str` argument")) return .err_ty;
                    try self.checkMono(c.args[0], try self.addRef(.shared, .str_ty));
                    return self.addRef(.shared, try self.addMono(.{ .slice = .u8_ty }));
                },
                .widen_fn, .narrow_fn, .wrap_fn => {
                    if (!try self.oneArg(c.args, span, "an integer conversion expects exactly one argument")) return .err_ty;
                    const src = try self.inferMono(c.args[0]);
                    const dst = try self.unifier.freshVar();
                    try self.conversions.append(self.out.arena.allocator(), .{ .eid = eid, .src = src, .dst = dst, .kind = bk });
                    return if (bk == .narrow_fn) try self.addNamed(self.bdef(.option_ty), &.{dst}) else dst;
                },
                .unbox_fn => {
                    if (!try self.oneArg(c.args, span, "`unbox` expects exactly one `Box<T>` argument")) return .err_ty;
                    const arg = self.out.type_arena.getMono(self.unifier.resolveMono(try self.inferMono(c.args[0])));
                    if (arg == .named and self.out.type_arena.getTypeDef(arg.named.def).builtin == .box_ty and arg.named.args.len >= 1) {
                        return arg.named.args[0];
                    }
                    try self.err(.type_mismatch, span, "`unbox` requires a `Box<T>` value", .{});
                    return .err_ty;
                },
                .some_ctor, .ok_ctor, .err_ctor => {
                    try self.rejectNamedArgs(c.args);
                    const bc = self.builtinCtor(bk).?;
                    const nt = try self.freshNamed(bc.td, c.type_args);
                    if (hint) |h| self.unifier.unifyMono(nt, h) catch {};
                    const names = try self.gpa.alloc(?SymbolId, c.args.len);
                    defer self.gpa.free(names);
                    @memset(names, null);
                    try self.checkCtorArgs(nt, self.out.type_arena.getTypeDef(bc.td).variants[bc.variant].fields, names, c.args, span);
                    return nt;
                },
                .panic_fn => {
                    try self.rejectNamedArgs(c.args);
                    for (c.args) |a| _ = try self.inferMono(a);
                    return .never;
                },
                else => {
                    try self.rejectNamedArgs(c.args);
                    for (c.args) |a| _ = try self.inferMono(a);
                    try self.err(.type_mismatch, span, "builtin `{s}` cannot be called", .{@tagName(bk)});
                    return .err_ty;
                },
            },
            .def => |did| {
                if (self.out.def_to_fn.get(did)) |fid| {
                    try self.rejectNamedArgs(c.args);
                    return self.checkDirectCall(eid, fid, c.type_args, c.args, null, hint, span);
                }
                const di = self.resolved.getDef(did);
                if (di.kind == .struct_def or (di.kind == .variant_def and di.parent_def != .none)) {
                    if (self.out.def_to_typedef.get(if (di.kind == .struct_def) did else di.parent_def)) |td_id| {
                        const td = self.out.type_arena.getTypeDef(td_id);
                        const names = try self.gpa.alloc(?SymbolId, c.args.len);
                        defer self.gpa.free(names);
                        for (c.args, names) |a, *n| n.* = self.ast.exprs.items[a.index()].argument_label;
                        const nt = try self.freshNamed(td_id, c.type_args);
                        if (hint) |h| self.unifier.unifyMono(nt, h) catch {};
                        try self.checkCtorArgs(nt, if (di.kind == .struct_def) td.fields else td.variants[di.sub_index].fields, names, c.args, span);
                        return nt;
                    }
                }
            },
            else => {},
        }
        try self.rejectNamedArgs(c.args);
        // A callable reached through a view or a Box is called in place (rule 33, rule 39).
        var callee_ty = self.unifier.resolveMono(try self.inferMono(c.callee));
        var via_view: ?types.RefKind = null;
        for (0..4) |_| switch (self.out.type_arena.getMono(callee_ty)) {
            .ref_ty => |r| {
                via_view = if (via_view == .shared) .shared else r.kind;
                callee_ty = self.unifier.resolveMono(r.inner);
            },
            .named => |n| if (self.out.type_arena.getTypeDef(n.def).builtin == .box_ty and n.args.len == 1) {
                callee_ty = self.unifier.resolveMono(n.args[0]);
            } else break,
            else => break,
        };
        const callee = self.out.type_arena.getMono(callee_ty);
        var params: []const MonoTypeId = &.{};
        var ret: MonoTypeId = .err_ty;
        var kind: types.FnTraitKind = .fn_shared;
        var is_unsafe = false;
        switch (callee) {
            .type_param => |tp| blk: {
                if (self.cur_fn_def != .none) if (self.out.def_to_fn.get(self.cur_fn_def)) |cfid| if (tp.index < self.out.getFn(cfid).generic_params.len) if (self.out.getFn(cfid).generic_params[tp.index].callable_bound) |cb| {
                    params = cb.params;
                    ret = cb.ret;
                    kind = cb.kind;
                    break :blk;
                };
                try self.err(.type_mismatch, span, "expected callable value", .{});
                return .err_ty;
            },
            .fn_mono => |f| {
                params = f.params;
                ret = f.ret;
                kind = f.kind;
                is_unsafe = f.is_unsafe;
            },
            .closure => |cc| {
                const ci = self.out.type_arena.getClosure(cc.id);
                params = ci.param_types;
                ret = ci.ret_type;
                kind = ci.kind;
            },
            .err_ty => return .err_ty,
            else => {
                for (c.args) |a| _ = try self.inferMono(a);
                try self.err(.type_mismatch, span, "expected callable value", .{});
                return .err_ty;
            },
        }
        if (kind == .fn_once and via_view != null) try self.err(.borrow_conflict, span, "a `once` function value is consumed by its call and cannot be called through a view", .{});
        if (kind == .fn_mut and !self.writableAutoBase(c.callee)) try self.err(.borrow_conflict, span, "calling `mut` function value requires a mutable binding or `&mut` view", .{});
        if (is_unsafe and !self.in_unsafe) try self.err(.unsafe_required, span, "unsafe function call requires unsafe block", .{});
        if (c.args.len != params.len) try self.err(.type_mismatch, span, "wrong function argument count", .{});
        for (c.args[0..@min(c.args.len, params.len)], 0..) |a, i| {
            try self.checkMutArgument(a, params[i]);
            try self.checkMono(a, params[i]);
        }
        return ret;
    }

    fn checkMutArgument(self: *Checker, a: ast_mod.ExprId, param: MonoTypeId) !void {
        // Rule 3: a `&mut` parameter takes a written `&mut` argument, even when the argument is already a view.
        if (self.out.type_arena.passModeOf(param) == .out_view) self.out_use = a;
        if (self.out.type_arena.passModeOf(param) == .mut_view) {
            const ak = self.ast.exprs.items[a.index()].kind;
            if (!(ak == .unary and ak.unary.op == .ref_mut)) try self.err(.type_mismatch, self.ast.exprs.items[a.index()].span, "a `&mut` parameter needs a written `&mut` argument (rule 3); for a view `p` write `&mut p`, which reborrows `*p`", .{});
        }
    }

    fn autoDeref(self: *const Checker, ty: MonoTypeId) MonoTypeId {
        return self.autoDerefPath(ty).ty;
    }

    fn autoDerefPath(self: *const Checker, ty: MonoTypeId) struct { ty: MonoTypeId, shared: bool } {
        var cur = self.unifier.resolveMono(ty);
        var shared = false;
        while (self.out.type_arena.autoDerefInner(cur)) |inner| {
            const m = self.out.type_arena.getMono(cur);
            if (m == .ref_ty and m.ref_ty.kind == .shared) shared = true;
            cur = self.unifier.resolveMono(inner);
        }
        return .{ .ty = cur, .shared = shared };
    }

    const scrutinee_msg = "pattern type differs from match scrutinee";

    /// Unifies the scrutinee with the type a struct or variant pattern names, and returns that type's fields
    /// together with the instantiated type arguments. Null (after a diagnostic) if the pattern names neither.
    fn patternCtor(self: *Checker, pid: ast_mod.PatternId, ty: MonoTypeId) anyerror!?struct { flds: []const types.FieldDef, args: []const MonoTypeId } {
        const pat = self.ast.patterns.items[pid.index()];
        if (self.ctorOfPattern(pid)) |pc| {
            const nt = try self.freshNamed(pc.td, &.{});
            try self.unifyOrErr(ty, nt, .type_mismatch, pat.span, scrutinee_msg);
            const td = self.out.type_arena.getTypeDef(pc.td);
            return .{ .flds = if (pc.variant) |v| td.variants[v].fields else td.fields, .args = self.out.type_arena.getMono(nt).named.args };
        }
        try self.err(.unresolved_name, pat.span, "pattern does not name a struct or variant", .{});
        return null;
    }

    /// The type definition (and variant, for an enum) that a path, call-form or struct pattern names.
    fn ctorOfPattern(self: *const Checker, pid: ast_mod.PatternId) ?struct { td: TypeDefId, variant: ?u32 } {
        switch (self.resolved.pat_res[pid.index()]) {
            .def => |did| {
                const di = self.resolved.getDef(did);
                const td_def = if (di.kind == .variant_def) di.parent_def else di.id;
                if ((di.kind != .variant_def and di.kind != .struct_def) or td_def == .none) return null;
                const td = self.out.def_to_typedef.get(td_def) orelse return null;
                return .{ .td = td, .variant = if (di.kind == .variant_def) di.sub_index else null };
            },
            .builtin => |bk| return if (self.builtinCtor(bk)) |bc| .{ .td = bc.td, .variant = bc.variant } else null,
            else => return null,
        }
    }

    fn bindPatternType(self: *Checker, pid: ast_mod.PatternId, ty: MonoTypeId) anyerror!void {
        const pat = self.ast.patterns.items[pid.index()];
        switch (pat.kind) {
            .literal => |e| if (self.ast.exprs.items[e.index()].kind == .char_lit) try self.unifyOrErr(ty, .char_ty, .type_mismatch, pat.span, scrutinee_msg) else return error.UnsupportedPattern,
            .alternatives => |alts| for (alts) |a| try self.bindPatternType(a, ty),
            // `&x` / `&mut x` bind a view of the component (grammar rule 10).
            .borrow => |b| if (self.resolved.pat_res[pid.index()] == .local) {
                self.out.local_types[self.resolved.pat_res[pid.index()].local.index()] = try self.addMono(.{ .ref_ty = .{ .kind = if (b.exclusive) .exclusive else .shared, .inner = self.unifier.resolveMono(ty) } });
            },
            .wildcard => {},
            .bool_lit => try self.unifyOrErr(ty, .bool_ty, .type_mismatch, pat.span, scrutinee_msg),
            .int_lit => |n| switch (self.out.type_arena.getMono(self.unifier.resolveMono(ty))) {
                .int_ty => |it| if (!literalFits(n, it)) try self.err(.type_mismatch, pat.span, "integer pattern exceeds the scrutinee type", .{}),
                .type_var => try self.unifyOrErr(ty, .u32_ty, .type_mismatch, pat.span, scrutinee_msg),
                .err_ty => {},
                else => try self.err(.type_mismatch, pat.span, scrutinee_msg, .{}),
            },
            .ident, .path => switch (self.resolved.pat_res[pid.index()]) {
                .local => |lid| self.out.local_types[lid.index()] = ty,
                .def, .builtin => if (try self.patternCtor(pid, ty)) |pc| {
                    if (pc.flds.len != 0) try self.err(.type_mismatch, pat.span, "variant pattern is missing its payload", .{});
                },
                else => {},
            },
            .tuple => |es| {
                var r = self.out.type_arena.getMono(self.unifier.resolveMono(ty));
                if (r == .type_var) {
                    const vs = try self.gpa.alloc(MonoTypeId, es.len);
                    defer self.gpa.free(vs);
                    for (vs) |*v| v.* = try self.unifier.freshVar();
                    try self.unifyOrErr(ty, try self.addMono(.{ .tuple = try self.out.type_arena.dupeSlice(MonoTypeId, vs) }), .type_mismatch, pat.span, scrutinee_msg);
                    r = self.out.type_arena.getMono(self.unifier.resolveMono(ty));
                }
                const ok = r == .tuple and r.tuple.len == es.len;
                if (!ok and r != .err_ty) try self.err(.type_mismatch, pat.span, "tuple pattern does not match the scrutinee type", .{});
                for (es, 0..) |e, i| try self.bindPatternType(e, if (ok) r.tuple[i] else .err_ty);
            },
            .variant_tuple => |vt| {
                const pc = try self.patternCtor(pid, ty);
                const n = if (pc) |p| p.flds.len else 0;
                if (pc != null and n != vt.elems.len) try self.err(.type_mismatch, pat.span, "variant pattern has {d} sub-pattern(s) but the variant has {d} field(s)", .{ vt.elems.len, n });
                for (vt.elems, 0..) |e, i| try self.bindPatternType(e, if (i < n) try self.instFieldTy(pc.?.args, pc.?.flds[i].ty) else .err_ty);
            },
            .struct_pat => |sp| {
                const pc = try self.patternCtor(pid, ty);
                for (sp.fields) |f| {
                    const fty: MonoTypeId = if (pc) |p| for (p.flds) |df| {
                        if (df.name == f.name) break try self.instFieldTy(p.args, df.ty);
                    } else blk: {
                        try self.err(.type_mismatch, f.span, "pattern names unknown field `{s}`", .{self.interner.resolve(f.name)});
                        break :blk .err_ty;
                    } else .err_ty;
                    if (f.pattern) |sub| try self.bindPatternType(sub, fty) else self.bindLocalAt(f.name, f.span.start, fty);
                }
            },
        }
    }

    /// How the body of one closure uses each binding it captures.
    const CapUse = struct { local: LocalId, read: bool = false, mut_: bool = false, through: bool = false, move: bool = false, store: ?Span = null };
    const CapAcc = enum { value, read, mut_, write, through };
    const CapCtx = struct { span: Span, uses: std.ArrayList(CapUse) = .empty };

    fn capRecord(self: *Checker, ctx: *CapCtx, lid: LocalId, acc: CapAcc, span: Span) !void {
        const li = self.resolved.getLocal(lid);
        // Declared inside the closure (its parameters, its own bindings): not a capture.
        if (li.span.start >= ctx.span.start and li.span.start < ctx.span.end) return;
        const u = for (ctx.uses.items) |*u| {
            if (u.local == lid) break u;
        } else blk: {
            try ctx.uses.append(self.gpa, .{ .local = lid });
            break :blk &ctx.uses.items[ctx.uses.items.len - 1];
        };
        switch (acc) {
            .read => u.read = true,
            .value => if (self.out.type_arena.isCopy(self.unifier.resolveMono(self.out.local_types[lid.index()]))) {
                u.read = true;
            } else {
                u.move = true;
            },
            .mut_ => u.mut_ = true,
            .write => {
                u.mut_ = true;
                u.store = u.store orelse span;
            },
            .through => u.through = true,
        }
    }

    /// The access a place expression makes to its root binding, given the access made to the place.
    fn capPlace(self: *Checker, ctx: *CapCtx, eid: ast_mod.ExprId, acc: CapAcc) anyerror!void {
        const e = self.ast.exprs.items[eid.index()];
        const arena = &self.out.type_arena;
        switch (e.kind) {
            .path => if (self.resolved.expr_res[eid.index()] == .local) try self.capRecord(ctx, self.resolved.expr_res[eid.index()].local, acc, e.span),
            .field, .index, .unary => {
                const base_e = switch (e.kind) {
                    .field => |f| f.base,
                    .index => |ix| blk: {
                        try self.capExpr(ctx, ix.idx);
                        break :blk ix.base;
                    },
                    .unary => |u| if (u.op == .deref) u.operand else return self.capExpr(ctx, eid),
                    else => unreachable,
                };
                const bt = arena.getMono(self.unifier.resolveMono(self.out.expr_types[base_e.index()]));
                switch (bt) {
                    // Through a view the base is only read; a write needs its exclusive authority.
                    .ref_ty => |r| try self.capPlace(ctx, base_e, if (acc == .write and arena.isViewKind(self.unifier.resolveMono(self.out.expr_types[eid.index()]))) .write else if ((acc == .mut_ or acc == .write or acc == .through) and r.kind != .shared) .through else .read),
                    .raw_ptr => try self.capPlace(ctx, base_e, .read),
                    // Owned storage (a field, an element, a Box's content): the same access to the base,
                    // except that copying a Copy part out only reads it.
                    else => try self.capPlace(ctx, base_e, if (acc == .value and arena.isCopy(self.unifier.resolveMono(self.out.expr_types[eid.index()]))) .read else acc),
                }
            },
            else => try self.capExpr(ctx, eid),
        }
    }

    fn capCalleeKind(self: *Checker, callee: ast_mod.ExprId) types.FnTraitKind {
        const ty = self.autoDeref(self.out.expr_types[callee.index()]);
        return switch (self.out.type_arena.getMono(ty)) {
            .closure => |c| self.out.type_arena.getClosure(c.id).kind,
            .fn_mono => |f| f.kind,
            .type_param => |tp| blk: {
                for (self.boundsOf(tp)) |b| if (b.fn_params != null) break :blk if (b.path.len > 0 and std.mem.eql(u8, self.interner.resolve(b.path[0]), "FnMut")) .fn_mut else if (b.path.len > 0 and std.mem.eql(u8, self.interner.resolve(b.path[0]), "FnOnce")) .fn_once else .fn_shared;
                break :blk .fn_shared;
            },
            else => .fn_shared,
        };
    }

    fn patHasBorrow(self: *const Checker, pid: ast_mod.PatternId, exclusive: bool) bool {
        return switch (self.ast.patterns.items[pid.index()].kind) {
            .borrow => |b| !exclusive or b.exclusive,
            .tuple => |es| for (es) |x| (if (self.patHasBorrow(x, exclusive)) break true) else false,
            .variant_tuple => |vt| for (vt.elems) |x| (if (self.patHasBorrow(x, exclusive)) break true) else false,
            .struct_pat => |sp| for (sp.fields) |f| (if (f.pattern) |sub| if (self.patHasBorrow(sub, exclusive)) break true) else false,
            .alternatives => |alts| for (alts) |x| (if (self.patHasBorrow(x, exclusive)) break true) else false,
            else => false,
        };
    }

    fn patMoves(self: *const Checker, pid: ast_mod.PatternId) bool {
        const res = self.resolved.pat_res[pid.index()];
        return switch (self.ast.patterns.items[pid.index()].kind) {
            .ident => res == .local and !self.out.type_arena.isCopy(self.unifier.resolveMono(self.out.local_types[res.local.index()])),
            .tuple => |es| for (es) |x| (if (self.patMoves(x)) break true) else false,
            .variant_tuple => |vt| for (vt.elems) |x| (if (self.patMoves(x)) break true) else false,
            .struct_pat => |sp| for (sp.fields) |f| {
                const sub = f.pattern orelse break true;
                if (self.patMoves(sub)) break true;
            } else false,
            else => false,
        };
    }

    /// Access a pattern makes to the value it matches (a `match` scrutinee or a binding's initialiser).
    fn capPattern(self: *Checker, ctx: *CapCtx, scrutinee: ast_mod.ExprId, pats: []const ast_mod.PatternId, is_let: bool) !void {
        // A binding that destructures an owned non-Copy value consumes it (lowering moves it into a
        // temporary first), whatever its binders copy: `Tok(v: v) = t` uses `t` up.
        if (is_let and pats.len == 1 and !self.patHasBorrow(pats[0], false) and !self.out.type_arena.isCopy(self.unifier.resolveMono(self.out.expr_types[scrutinee.index()]))) switch (self.ast.patterns.items[pats[0].index()].kind) {
            .tuple, .struct_pat, .variant_tuple => return self.capPlace(ctx, scrutinee, .value),
            .path => if (self.out.type_arena.isLinear(self.unifier.resolveMono(self.out.expr_types[scrutinee.index()]))) return self.capPlace(ctx, scrutinee, .value),
            else => {},
        };
        var borrows = false;
        var excl = false;
        var moves = false;
        var all_wild = true;
        for (pats) |pid| {
            borrows = borrows or self.patHasBorrow(pid, false);
            excl = excl or self.patHasBorrow(pid, true);
            moves = moves or self.patMoves(pid);
            if (self.ast.patterns.items[pid.index()].kind != .wildcard) all_wild = false;
        }
        if (excl) return self.capPlace(ctx, scrutinee, .mut_);
        if (borrows or all_wild or !moves) return self.capPlace(ctx, scrutinee, .read);
        try self.capPlace(ctx, scrutinee, .value);
    }

    /// A value context: what lowering does to each sub-expression of `eid`.
    fn capExpr(self: *Checker, ctx: *CapCtx, eid: ast_mod.ExprId) anyerror!void {
        const e = self.ast.exprs.items[eid.index()];
        if (self.out.implicit_borrows.contains(eid)) return self.capPlace(ctx, eid, .read);
        switch (e.kind) {
            .path, .field, .index => try self.capPlace(ctx, eid, .value),
            .unary => |u| switch (u.op) {
                .deref => try self.capPlace(ctx, eid, .value),
                .ref_shared => try self.capPlace(ctx, u.operand, .read),
                .ref_mut => try self.capPlace(ctx, u.operand, if (self.out.mut_reborrow_exprs.contains(eid)) .through else .mut_),
                .ref_out => try self.capPlace(ctx, u.operand, .write),
                else => try self.capExpr(ctx, u.operand),
            },
            .range_expr => |r| {
                try self.capExpr(ctx, r.start);
                try self.capExpr(ctx, r.end);
            },
            .binary => |b| switch (b.op) {
                .assign => {
                    try self.capExpr(ctx, b.rhs);
                    try self.capPlace(ctx, b.lhs, .write);
                },
                .add_assign, .sub_assign, .mul_assign, .div_assign, .rem_assign => {
                    try self.capExpr(ctx, b.rhs);
                    try self.capPlace(ctx, b.lhs, .write);
                },
                .eq, .ne, .lt, .le, .gt, .ge => {
                    try self.capPlace(ctx, b.lhs, .read);
                    try self.capPlace(ctx, b.rhs, .read);
                },
                else => {
                    try self.capExpr(ctx, b.lhs);
                    try self.capExpr(ctx, b.rhs);
                },
            },
            .call => |c| {
                switch (self.resolved.expr_res[c.callee.index()]) {
                    .builtin, .def => {},
                    else => try self.capPlace(ctx, c.callee, switch (self.capCalleeKind(c.callee)) {
                        .fn_shared => .read,
                        .fn_mut => .mut_,
                        .fn_once => .value,
                    }),
                }
                for (c.args) |a| try self.capExpr(ctx, a);
            },
            .method_call => |mc| {
                const target = self.out.method_targets.get(eid);
                const name = self.interner.resolve(mc.method);
                const mode: ?types.PassMode = if (target) |t| self.out.type_arena.passModeOf(self.out.getFn(t.id).param_types[0]) else null;
                const acc: CapAcc = if (self.out.receiver_borrows.get(eid)) |rb|
                    (if (self.out.type_arena.passModeOf(rb) == .mut_view) .mut_ else .read)
                else if (target == null and (std.mem.eql(u8, name, "push") or std.mem.eql(u8, name, "write")))
                    .mut_
                else if (target == null or mode == .shared_view)
                    .read
                else if (mode == .mut_view) .mut_ else .value;
                try self.capPlace(ctx, mc.receiver, acc);
                for (mc.args) |a| try self.capExpr(ctx, a);
            },
            .match_expr => |me| {
                const pats = try self.gpa.alloc(ast_mod.PatternId, me.arms.len);
                defer self.gpa.free(pats);
                for (me.arms, pats) |arm, *p| p.* = arm.pattern;
                try self.capPattern(ctx, me.scrutinee, pats, false);
                for (me.arms) |arm| {
                    if (arm.guard) |g| try self.capExpr(ctx, g);
                    try self.capExpr(ctx, arm.body);
                }
            },
            .block => |b| {
                for (b.stmts) |sid| switch (self.ast.stmts.items[sid.index()].kind) {
                    .let_stmt => |ls| if (ls.init) |ie| try self.capPattern(ctx, ie, &.{ls.pattern}, true),
                    .expr_stmt => |es| try self.capExpr(ctx, es.expr),
                    .item_stmt => {},
                };
                if (b.tail) |t| try self.capExpr(ctx, t);
            },
            .if_expr => |ife| {
                try self.capExpr(ctx, ife.cond);
                try self.capExpr(ctx, ife.then_branch);
                if (ife.else_branch) |eb| try self.capExpr(ctx, eb);
            },
            .while_expr => |we| {
                try self.capExpr(ctx, we.cond);
                try self.capExpr(ctx, we.body);
            },
            .for_expr => |fe| {
                try self.capExpr(ctx, fe.iter);
                try self.capExpr(ctx, fe.body);
            },
            .tuple_lit, .array_lit => |es| for (es) |x| try self.capExpr(ctx, x),
            .array_repeat => |ar| try self.capExpr(ctx, ar.elem),
            // An inner closure uses each binding it captures the way it holds it.
            .closure => if (self.out.expr_closure.get(eid)) |cid| if (self.out.closure_captures.get(cid)) |caps| for (caps) |cap| {
                try self.capRecord(ctx, cap.local, switch (cap.mode) {
                    .copy, .by_ref => .read,
                    .by_mut => .mut_,
                    .by_value => .value,
                }, e.span);
            },
            .unsafe_block, .loop_expr, .try_op, .become_expr => |x| try self.capExpr(ctx, x),
            .return_expr, .break_expr => |rv| if (rv) |x| try self.capExpr(ctx, x),
            .ascribe => |asc| try self.capExpr(ctx, asc.expr),
            else => {},
        }
    }

    /// Infers how the closure holds each capture (rule 35) and its kind (rule 34).
    fn analyzeClosure(self: *Checker, eid: ast_mod.ExprId, cl: anytype, param_monos: []const MonoTypeId, ret_mono: MonoTypeId) anyerror!MonoTypeId {
        var ctx: CapCtx = .{ .span = self.ast.exprs.items[eid.index()].span };
        defer ctx.uses.deinit(self.gpa);
        try self.capExpr(&ctx, cl.body);
        const arena = &self.out.type_arena;
        var kind: types.FnTraitKind = .fn_shared;
        const n = ctx.uses.items.len;
        const caps = try self.out.arena.allocator().alloc(tir.CaptureEntry, n);
        const cap_tys = try self.gpa.alloc(MonoTypeId, n);
        defer self.gpa.free(cap_tys);
        const modes = try self.gpa.alloc(types.CaptureMode, n);
        defer self.gpa.free(modes);
        const fields = try self.gpa.alloc(MonoTypeId, n);
        defer self.gpa.free(fields);
        for (ctx.uses.items, 0..) |u, i| {
            const li = self.resolved.getLocal(u.local);
            const ty = self.unifier.resolveMono(self.out.local_types[u.local.index()]);
            const props = arena.propsOf(ty);
            // Rule 37: a captured view-kind binding is never held by `&mut`.
            const mode: types.CaptureMode = if (cl.is_move or u.move)
                .by_value
            else if (!li.is_mut and props.copy)
                .copy
            else if (props.isViewKind() and (u.mut_ or u.through))
                .by_value
            else if (u.mut_)
                .by_mut
            else
                .by_ref;
            cap_tys[i] = ty;
            modes[i] = mode;
            fields[i] = switch (mode) {
                .copy, .by_value => ty,
                .by_ref => try self.addRef(.shared, ty),
                .by_mut => try self.addRef(.exclusive, ty),
            };
            caps[i] = .{ .local = u.local, .ty = ty, .mode = mode, .store = u.store };
            // Rule 34 (and 36: a held non-Discard value has to be consumed, so the closure runs once).
            if (u.move or (mode == .by_value and !props.discard)) {
                kind = .fn_once;
            } else if ((u.mut_ or u.through) and kind == .fn_shared) kind = .fn_mut;
        }
        var info = types.ClosureInfo{
            .id = @fromBackingInt(@intCast(0)),
            .kind = kind,
            .is_move = cl.is_move,
            .param_types = try arena.dupeSlice(MonoTypeId, param_monos),
            .ret_type = ret_mono,
            .capture_types = try arena.dupeSlice(MonoTypeId, cap_tys),
            .modes = try arena.dupeSlice(types.CaptureMode, modes),
            .field_types = try arena.dupeSlice(MonoTypeId, fields),
            .owner = self.out.def_to_fn.get(self.cur_fn_def) orelse .none,
        };
        const existing = self.out.expr_closure.get(eid);
        const cid = if (existing) |id| blk: {
            const prev = arena.getClosure(id);
            info.id = id;
            info.owner = prev.owner;
            info.in_bound = prev.in_bound;
            arena.closures.items[id.index()] = info;
            break :blk id;
        } else try arena.addClosure(self.gpa, info);
        try self.out.expr_closure.put(self.gpa, eid, cid);
        try self.out.closure_captures.put(self.gpa, cid, caps);
        // No type arguments yet: monomorphisation puts in the owner instance's (`TypeArena.substituteInstance`).
        const cm = if (existing != null) self.out.expr_types[eid.index()] else try self.addMono(.{ .closure = .{ .id = cid } });
        arena.closures.items[cid.index()].env_type = if (n == 0) .unit else switch (kind) {
            .fn_shared => try self.addRef(.shared, cm),
            .fn_mut => try self.addRef(.exclusive, cm),
            .fn_once => cm,
        };
        self.out.expr_types[eid.index()] = cm;
        return cm;
    }

    fn checkMatchExhaustiveness(self: *Checker, span: Span, scr_ty: MonoTypeId, arms: []const ast_mod.MatchArm) !void {
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        var rows: std.ArrayList(PatRow) = .empty;
        // A guarded arm may fall through, so it covers nothing.
        for (arms) |arm| if (arm.guard == null) switch (self.ast.patterns.items[arm.pattern.index()].kind) {
            .alternatives => |alts| for (alts) |a| try rows.append(arena.allocator(), try arena.allocator().dupe(?ast_mod.PatternId, &.{a})),
            else => try rows.append(arena.allocator(), try arena.allocator().dupe(?ast_mod.PatternId, &.{arm.pattern})),
        };
        if (!try self.patternsExhaustive(arena.allocator(), rows.items, &.{scr_ty})) try self.err(.non_exhaustive_match, span, "non-exhaustive `match`: some value of the scrutinee is not covered", .{});
    }

    /// A binding pattern (`let`, `for`) must match every value of its type.
    fn checkIrrefutable(self: *Checker, pid: ast_mod.PatternId, ty: MonoTypeId) !void {
        if (self.patHead(pid) == .wild) return; // a plain binder or `_` matches everything
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        const row = try arena.allocator().dupe(?ast_mod.PatternId, &.{pid});
        if (!try self.patternsExhaustive(arena.allocator(), &.{row}, &.{ty})) try self.err(.non_exhaustive_match, self.ast.patterns.items[pid.index()].span, "refutable pattern in a binding; use `match`", .{});
    }

    /// One pattern per column; null is a wildcard.
    const PatRow = []const ?ast_mod.PatternId;
    const PatHead = union(enum) { wild, bool_lit: bool, int_lit, ctor: ?u32, tuple };

    fn patHead(self: *const Checker, p: ?ast_mod.PatternId) PatHead {
        const pid = p orelse return .wild;
        return switch (self.ast.patterns.items[pid.index()].kind) {
            .wildcard, .borrow => .wild,
            .bool_lit => |v| .{ .bool_lit = v },
            // Literal and alternative patterns are refutable and not analysed further: they cover nothing.
            .int_lit, .literal, .alternatives => .int_lit,
            .tuple => .tuple,
            // A bare name is a binding unless it resolved to a variant or struct.
            .ident, .path, .variant_tuple, .struct_pat => if (self.ctorOfPattern(pid)) |pc| .{ .ctor = pc.variant } else .wild,
        };
    }

    /// Sub-patterns of a constructor pattern laid out against the constructor's `flds` (`n` columns);
    /// a field the pattern does not mention is a wildcard.
    fn subPatterns(self: *const Checker, a: std.mem.Allocator, pid: ast_mod.PatternId, flds: []const types.FieldDef, n: usize) !PatRow {
        const out = try a.alloc(?ast_mod.PatternId, n);
        @memset(out, null);
        switch (self.ast.patterns.items[pid.index()].kind) {
            .tuple => |es| for (es, 0..) |e, i| if (i < n) {
                out[i] = e;
            },
            .variant_tuple => |vt| for (vt.elems, 0..) |e, i| if (i < n) {
                out[i] = e;
            },
            .struct_pat => |sp| for (sp.fields) |f| for (flds, 0..) |df, i| if (df.name == f.name and i < n) {
                out[i] = f.pattern;
            },
            else => {},
        }
        return out;
    }

    /// Usefulness check (Maranget): true iff every value vector of types `tys` is matched by some row.
    fn patternsExhaustive(self: *Checker, a: std.mem.Allocator, rows: []const PatRow, tys: []const MonoTypeId) anyerror!bool {
        if (tys.len == 0) return rows.len > 0;
        const m = self.out.type_arena.getMono(self.unifier.resolveMono(tys[0]));
        var any_head = false;
        for (rows) |r| if (self.patHead(r[0]) != .wild) {
            any_head = true;
        };
        // The constructors of the first column's type; null when it has no finite set (integers, opaque types).
        const Ctor = struct { head: PatHead, flds: []const types.FieldDef = &.{}, tys: []const MonoTypeId = &.{} };
        var ctors: ?[]const Ctor = null;
        if (any_head) switch (m) {
            .bool_ty => ctors = try a.dupe(Ctor, &.{ .{ .head = .{ .bool_lit = true } }, .{ .head = .{ .bool_lit = false } } }),
            .tuple => |es| ctors = try a.dupe(Ctor, &.{.{ .head = .tuple, .tys = es }}),
            .named => |n| {
                const td = self.out.type_arena.getTypeDef(n.def);
                const list = try a.alloc(Ctor, if (td.kind == .enum_def) td.variants.len else 1);
                for (list, 0..) |*c, i| {
                    const flds = if (td.kind == .enum_def) td.variants[i].fields else td.fields;
                    const ftys = try a.alloc(MonoTypeId, flds.len);
                    for (flds, ftys) |f, *ft| ft.* = try self.instFieldTy(n.args, f.ty);
                    c.* = .{ .head = .{ .ctor = if (td.kind == .enum_def) @intCast(i) else null }, .flds = flds, .tys = ftys };
                }
                // An enum without variants (an opaque builtin) has no constructor to enumerate.
                if (list.len > 0 and (td.kind != .enum_def or td.variants.len > 0)) ctors = list;
            },
            else => {},
        };
        if (ctors) |cs| {
            for (cs) |c| {
                var spec: std.ArrayList(PatRow) = .empty;
                for (rows) |r| {
                    const h = self.patHead(r[0]);
                    if (h != .wild and !std.meta.eql(h, c.head)) continue;
                    const sub = if (h == .wild) blk: {
                        const w = try a.alloc(?ast_mod.PatternId, c.tys.len);
                        @memset(w, null);
                        break :blk w;
                    } else try self.subPatterns(a, r[0].?, c.flds, c.tys.len);
                    try spec.append(a, try std.mem.concat(a, ?ast_mod.PatternId, &.{ sub, r[1..] }));
                }
                if (!try self.patternsExhaustive(a, spec.items, try std.mem.concat(a, MonoTypeId, &.{ c.tys, tys[1..] }))) return false;
            }
            return true;
        }
        // No finite constructor set (or no row inspects this column): only rows that ignore the column cover it.
        var def: std.ArrayList(PatRow) = .empty;
        for (rows) |r| if (self.patHead(r[0]) == .wild) try def.append(a, r[1..]);
        return self.patternsExhaustive(a, def.items, tys[1..]);
    }
};

test "Sema enforces Escape, unsafe, match exhaustiveness, coherence, named-arg rules, and pub from privacy" {
    const gpa = std.testing.allocator;
    const src =
        \\enum Color { Red, Green, Blue }
        \\struct BadHolder { r: &u32 }
        \\view struct GoodView { r: &u32 }
        \\fn bad_match(c: Color) -> u32 { match c { Red -> 1; Green -> 2 } }
        \\fn bad_ptr(p: *u32) -> u32 { *p }
        \\trait Foo {}
        \\enum Bar { BarValue }
        \\impl Foo for Bar {}
        \\impl Foo for Bar {}
        \\fn helper(x: u32) -> u32 = x
        \\fn bad_named() -> u32 = helper(x: 1)
        \\pub struct Secret { pub ok: u32, hidden: u32 }
        \\pub fn leak_from(s: &Secret) -> &u32 from s.hidden = &s.hidden
    ;
    var interner = try base.Interner.init(gpa);
    defer interner.deinit(gpa);
    var diags: base.DiagnosticBag = .{};
    defer diags.deinit(gpa);
    var ast = try syntax.parseSource(gpa, .none, src, &interner, &diags);
    defer ast.deinit(gpa);
    var resolved = try resolve.resolveModule(gpa, &ast, &interner, &diags);
    defer resolved.deinit(gpa);
    var typed = try typecheckModule(gpa, &ast, &resolved, &interner, &diags);
    defer typed.deinit(gpa);
    try std.testing.expect(diags.hasCode(.escape_violation) and diags.hasCode(.non_exhaustive_match) and diags.hasCode(.unsafe_required) and diags.hasCode(.overlapping_impl) and diags.hasCode(.invalid_named_argument) and diags.hasCode(.private_field_in_from));
}
