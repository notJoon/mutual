const std = @import("std");
const base = @import("mutual_base");
const SymbolId = base.SymbolId;

pub const MonoTypeId = enum(u32) {
    unit = 0,
    never = 1,
    bool_ty = 2,
    char_ty = 3,
    str_ty = 4,
    usize_ty = 5,
    isize_ty = 6,
    u8_ty = 7,
    u32_ty = 8,
    u64_ty = 9,
    i32_ty = 10,
    i64_ty = 11,
    err_ty = 12,
    _,
    pub fn index(self: MonoTypeId) usize {
        return @backingInt(self);
    }
};
pub const TypeVarId = enum(u32) {
    _,
    pub fn index(self: TypeVarId) usize {
        return @backingInt(self);
    }
};
pub const TypeDefId = enum(u32) {
    none = std.math.maxInt(u32),
    _,
    pub fn index(self: TypeDefId) usize {
        return @backingInt(self);
    }
};
pub const FnId = enum(u32) {
    none = std.math.maxInt(u32),
    _,
    pub fn index(self: FnId) usize {
        return @backingInt(self);
    }
};
pub const StaticId = enum(u32) {
    none = std.math.maxInt(u32),
    _,
    pub fn index(self: StaticId) usize {
        return @backingInt(self);
    }
};
pub const ClosureId = enum(u32) {
    _,
    pub fn index(self: ClosureId) usize {
        return @backingInt(self);
    }
};

pub const IntType = struct {
    signed: bool,
    bits: u16,
    is_ptr_sized: bool = false,
    pub fn eql(a: IntType, b: IntType) bool {
        return a.signed == b.signed and a.bits == b.bits and a.is_ptr_sized == b.is_ptr_sized;
    }
    pub fn parseName(name: []const u8) ?IntType {
        return std.StaticStringMap(IntType).initComptime(.{
            .{ "usize", IntType{ .signed = false, .bits = 64, .is_ptr_sized = true } }, .{ "isize", IntType{ .signed = true, .bits = 64, .is_ptr_sized = true } },
            .{ "u8", IntType{ .signed = false, .bits = 8 } },                           .{ "u16", IntType{ .signed = false, .bits = 16 } },
            .{ "u32", IntType{ .signed = false, .bits = 32 } },                         .{ "u64", IntType{ .signed = false, .bits = 64 } },
            .{ "i8", IntType{ .signed = true, .bits = 8 } },                            .{ "i16", IntType{ .signed = true, .bits = 16 } },
            .{ "i32", IntType{ .signed = true, .bits = 32 } },                          .{ "i64", IntType{ .signed = true, .bits = 64 } },
        }).get(name);
    }
};

pub const RefKind = enum(u8) { shared, exclusive, out };
pub const PassMode = enum(u8) { owned, shared_view, mut_view, out_view };
pub const UsageGrade = enum(u8) { copy, affine, linear };
pub const FnTraitKind = enum(u8) { fn_shared, fn_mut, fn_once };
pub const CallableKind = enum(u8) { fn_ptr, impl_fn, dyn_fn };
pub const StructLayout = enum(u8) { default, @"extern" };
pub const TypeDefKind = enum(u8) { struct_def, enum_def };
pub const BuiltinTypeKind = enum(u8) { none, box_ty, option_ty, result_ty };

pub const TypeProps = packed struct {
    sized: bool = true,
    copy: bool = false,
    discard: bool = true,
    escape: bool = true,
    pub fn satisfies(self: TypeProps, param: GenericParamDef) bool {
        return (!param.require_discard or self.discard) and (!param.require_escape or self.escape) and
            (!param.require_copy or self.copy);
    }
    pub const all_copy: TypeProps = .{ .copy = true };
    pub fn usageGrade(self: TypeProps) UsageGrade {
        return if (!self.discard) .linear else if (self.copy) .copy else .affine;
    }
    pub fn isViewKind(self: TypeProps) bool {
        return !self.escape;
    }
    pub fn combineField(self: TypeProps, f: TypeProps) TypeProps {
        return .{ .copy = self.copy and f.copy, .sized = self.sized and f.sized, .discard = self.discard and f.discard, .escape = self.escape and f.escape };
    }
    pub fn combineNoCopy(self: TypeProps, f: TypeProps) TypeProps {
        return .{ .copy = false, .sized = self.sized and f.sized, .discard = self.discard and f.discard, .escape = self.escape and f.escape };
    }
};

pub const CallableBound = struct { kind: FnTraitKind, params: []const MonoTypeId, ret: MonoTypeId };
pub const TraitBound = struct { name: SymbolId, args: []const MonoTypeId };
pub const GenericParamDef = struct { name: SymbolId, require_discard: bool = true, require_escape: bool = true, require_copy: bool = false, callable_bound: ?CallableBound = null, trait_bounds: []const TraitBound = &.{} };
pub const FieldDef = struct { is_pub: bool = true, name: SymbolId, ty: MonoTypeId };
pub const VariantDef = struct { name: SymbolId, fields: []const FieldDef };

pub const TypeDef = struct {
    generic_owner: ?u32 = null,
    id: TypeDefId,
    name: SymbolId,
    kind: TypeDefKind,
    is_pub: bool = false,
    is_view: bool = false,
    is_linear: bool = false,
    derive_copy: bool = false,
    has_drop: bool = false,
    layout: StructLayout = .default,
    generic_params: []const GenericParamDef = &.{},
    fields: []const FieldDef = &.{},
    variants: []const VariantDef = &.{},
    builtin: BuiltinTypeKind = .none,

    pub fn visibleInFrom(self: *const TypeDef, index: usize, impl_owner: ?TypeDefId) bool {
        return impl_owner == self.id or (self.is_pub and self.fields[index].is_pub);
    }
};

/// How a closure holds one captured binding (grammar rule 35): a copy, a shared or exclusive view, or the value itself.
pub const CaptureMode = enum(u8) { copy, by_ref, by_mut, by_value };

pub const ClosureInfo = struct {
    id: ClosureId,
    kind: FnTraitKind,
    is_move: bool,
    param_types: []const MonoTypeId,
    ret_type: MonoTypeId,
    /// One entry per capture: the captured binding's type, how it is held, and the environment field's
    /// type (`T` for a copy or a value, `&T` / `&mut T` for a view). The environment is laid out like a
    /// tuple of `field_types`; its types mention the owner function's type parameters.
    capture_types: []const MonoTypeId,
    modes: []const CaptureMode = &.{},
    field_types: []const MonoTypeId = &.{},
    /// The function whose body contains the closure; closure types carry its type arguments.
    owner: FnId = .none,
    /// The closure's body, lowered as a function of its own (appended after the module's functions).
    body: FnId = .none,
    /// The body's environment parameter: `&C`, `&mut C` or `C` by the closure's kind; `unit` when it captures nothing.
    env_type: MonoTypeId = .unit,
    /// Placed where a callable bound, `dyn` or `fn` is expected: callers know only the bound, so
    /// the body's flows are restricted (rule 37).
    in_bound: bool = false,
};

pub const MonoType = union(enum) {
    unit,
    never,
    bool_ty,
    char_ty,
    str_ty,
    int_ty: IntType,
    err_ty,
    type_var: TypeVarId,
    /// Identity is (owner, index): `owner` names the declaring generic parameter list, so a type definition's
    /// parameter never equals a function's parameter that happens to share its index.
    type_param: struct { owner: u32, index: u32, name: SymbolId, allow_non_escape: bool = false, allow_linear: bool = false, copy: bool = false },
    named: struct { def: TypeDefId, args: []const MonoTypeId },
    ref_ty: struct { kind: RefKind, inner: MonoTypeId },
    raw_ptr: struct { is_mut: bool, inner: MonoTypeId },
    slice: MonoTypeId,
    array: struct { elem: MonoTypeId, len: u64 },
    tuple: []const MonoTypeId,
    /// `escape`: a `dyn` written with `+ Escape` (rule 24); a `fn` pointer is always Escape.
    fn_mono: struct { is_unsafe: bool = false, kind: FnTraitKind = .fn_shared, callable: CallableKind = .fn_ptr, escape: bool = false, params: []const MonoTypeId, ret: MonoTypeId },
    /// `args` are the owner function's type arguments: one closure expression in a generic function is
    /// a distinct type (and body instance) per instance of that function.
    closure: struct { id: ClosureId, args: []const MonoTypeId = &.{} },
};

pub const SubstEntry = struct { idx: u32, repl: MonoTypeId };

/// Arguments are interpreted in the parent environment. A function instance
/// uses a single index space for method and enclosing parameters.
pub const TypeEnv = struct {
    owner: ?u32 = null,
    args: []const MonoTypeId,
    outer: ?*const TypeEnv = null,

    pub fn resolve(arena: *const TypeArena, ty: MonoTypeId, env: ?*const TypeEnv) struct { ty: MonoTypeId, env: ?*const TypeEnv } {
        var t = ty;
        var e = env;
        while (arena.getMono(t) == .type_param) {
            const cur = e orelse break;
            const p = arena.getMono(t).type_param;
            if ((cur.owner == null or cur.owner == p.owner) and p.index < cur.args.len) t = cur.args[p.index];
            e = cur.outer;
        }
        return .{ .ty = t, .env = e };
    }
};

pub const TypeArena = struct {
    monos: std.ArrayList(MonoType) = .empty,
    type_defs: std.ArrayList(TypeDef) = .empty,
    closures: std.ArrayList(ClosureInfo) = .empty,
    slice_arena: std.heap.ArenaAllocator,

    pub fn init(gpa: std.mem.Allocator) !TypeArena {
        var self: TypeArena = .{ .slice_arena = std.heap.ArenaAllocator.init(gpa) };
        errdefer self.deinit(gpa);
        try self.monos.appendSlice(gpa, &.{
            .unit,                                                                 .never,                                                               .bool_ty,                                       .char_ty,                                        .str_ty,
            .{ .int_ty = .{ .signed = false, .bits = 64, .is_ptr_sized = true } }, .{ .int_ty = .{ .signed = true, .bits = 64, .is_ptr_sized = true } }, .{ .int_ty = .{ .signed = false, .bits = 8 } }, .{ .int_ty = .{ .signed = false, .bits = 32 } }, .{ .int_ty = .{ .signed = false, .bits = 64 } },
            .{ .int_ty = .{ .signed = true, .bits = 32 } },                        .{ .int_ty = .{ .signed = true, .bits = 64 } },                       .err_ty,
        });
        return self;
    }

    pub fn deinit(self: *TypeArena, gpa: std.mem.Allocator) void {
        self.monos.deinit(gpa);
        self.type_defs.deinit(gpa);
        self.closures.deinit(gpa);
        self.slice_arena.deinit();
    }
    pub fn dupeSlice(self: *TypeArena, comptime T: type, items: []const T) ![]const T {
        return if (items.len == 0) &.{} else try self.slice_arena.allocator().dupe(T, items);
    }

    pub fn substitute(self: *TypeArena, gpa: std.mem.Allocator, id: MonoTypeId, map: []const SubstEntry, bindings: []const ?MonoTypeId) error{OutOfMemory}!MonoTypeId {
        return self.substituteImpl(gpa, id, map, bindings, false);
    }

    /// Substitution inside an instance of a generic function: a closure type of that function (still
    /// without type arguments, as sema and lowering leave it) also takes the instance's arguments.
    pub fn substituteInstance(self: *TypeArena, gpa: std.mem.Allocator, id: MonoTypeId, map: []const SubstEntry) error{OutOfMemory}!MonoTypeId {
        return self.substituteImpl(gpa, id, map, &.{}, true);
    }

    fn substituteImpl(self: *TypeArena, gpa: std.mem.Allocator, id: MonoTypeId, map: []const SubstEntry, bindings: []const ?MonoTypeId, fill: bool) error{OutOfMemory}!MonoTypeId {
        if (map.len == 0 and bindings.len == 0) return id;
        var ty = self.getMono(id);
        switch (ty) {
            .type_param => |p| {
                for (map) |s| if (p.index == s.idx) return s.repl;
                return id;
            },
            .type_var => |v| return if (v.index() < bindings.len and bindings[v.index()] != null) self.substituteImpl(gpa, bindings[v.index()].?, map, bindings, fill) else id,
            inline .ref_ty, .raw_ptr => |*r| r.inner = try self.substituteImpl(gpa, r.inner, map, bindings, fill),
            .array => |*a| a.elem = try self.substituteImpl(gpa, a.elem, map, bindings, fill),
            .slice => |*e| e.* = try self.substituteImpl(gpa, e.*, map, bindings, fill),
            .named => |*n| n.args = try self.substituteList(gpa, n.args, map, bindings, fill),
            .tuple => |*es| es.* = try self.substituteList(gpa, es.*, map, bindings, fill),
            .fn_mono => |*f| {
                f.params = try self.substituteList(gpa, f.params, map, bindings, fill);
                f.ret = try self.substituteImpl(gpa, f.ret, map, bindings, fill);
            },
            .closure => |*c| if (c.args.len > 0) {
                c.args = try self.substituteList(gpa, c.args, map, bindings, fill);
            } else if (fill and map.len > 0) {
                const args = try self.slice_arena.allocator().alloc(MonoTypeId, map.len);
                for (map) |e| if (e.idx < args.len) {
                    args[e.idx] = e.repl;
                };
                c.args = args;
            } else return id,
            else => return id,
        }
        return if (std.meta.eql(self.getMono(id), ty)) id else self.addMono(gpa, ty);
    }

    fn substituteList(self: *TypeArena, gpa: std.mem.Allocator, ids: []const MonoTypeId, map: []const SubstEntry, bindings: []const ?MonoTypeId, fill: bool) error{OutOfMemory}![]const MonoTypeId {
        var next: ?[]MonoTypeId = null;
        for (ids, 0..) |id, i| {
            const ty = try self.substituteImpl(gpa, id, map, bindings, fill);
            if (ty != id and next == null) next = try self.slice_arena.allocator().dupe(MonoTypeId, ids);
            if (next) |copy| copy[i] = ty;
        }
        return next orelse ids;
    }

    pub fn sameMono(self: *const TypeArena, left: MonoTypeId, right: MonoTypeId) bool {
        if (left == right) return true;
        const a = self.getMono(left);
        const b = self.getMono(right);
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        return switch (a) {
            .ref_ty => |r| r.kind == b.ref_ty.kind and self.sameMono(r.inner, b.ref_ty.inner),
            .raw_ptr => |p| p.is_mut == b.raw_ptr.is_mut and self.sameMono(p.inner, b.raw_ptr.inner),
            .array => |ar| ar.len == b.array.len and self.sameMono(ar.elem, b.array.elem),
            .slice => |e| self.sameMono(e, b.slice),
            .named => |n| n.def == b.named.def and self.sameTypes(n.args, b.named.args),
            .fn_mono => |f| f.is_unsafe == b.fn_mono.is_unsafe and f.kind == b.fn_mono.kind and f.callable == b.fn_mono.callable and f.escape == b.fn_mono.escape and self.sameTypes(f.params, b.fn_mono.params) and self.sameMono(f.ret, b.fn_mono.ret),
            .tuple => |es| self.sameTypes(es, b.tuple),
            .type_param => |p| p.owner == b.type_param.owner and p.index == b.type_param.index,
            .closure => |c| c.id == b.closure.id and self.sameTypes(c.args, b.closure.args),
            else => std.meta.eql(a, b),
        };
    }
    /// Does the instance target `pat` (whose type parameters are the instance's own) describe `ty`? Binds them.
    pub fn matchTarget(ta: *const TypeArena, pat: MonoTypeId, ty: MonoTypeId, binds: []?MonoTypeId) bool {
        const p = ta.getMono(pat);
        if (p == .type_param and p.type_param.index < binds.len) {
            const slot = &binds[p.type_param.index];
            if (slot.*) |b| return ta.sameMono(b, ty);
            slot.* = ty;
            return true;
        }
        if (pat == ty and binds.len == 0) return true;
        const t = ta.getMono(ty);
        if (std.meta.activeTag(p) != std.meta.activeTag(t)) return false;
        return switch (p) {
            .named => |n| n.def == t.named.def and n.args.len == t.named.args.len and for (n.args, t.named.args) |a, b| (if (!matchTarget(ta, a, b, binds)) break false) else true,
            .fn_mono => |f| blk: {
                const other = t.fn_mono;
                if (f.is_unsafe != other.is_unsafe or f.kind != other.kind or f.callable != other.callable or f.escape != other.escape or f.params.len != other.params.len) break :blk false;
                for (f.params, other.params) |a, b| if (!matchTarget(ta, a, b, binds)) break :blk false;
                break :blk matchTarget(ta, f.ret, other.ret, binds);
            },
            .raw_ptr => |r| r.is_mut == t.raw_ptr.is_mut and matchTarget(ta, r.inner, t.raw_ptr.inner, binds),
            .ref_ty => |r| r.kind == t.ref_ty.kind and matchTarget(ta, r.inner, t.ref_ty.inner, binds),
            .slice => |e| matchTarget(ta, e, t.slice, binds),
            .array => |a| a.len == t.array.len and matchTarget(ta, a.elem, t.array.elem, binds),
            .tuple => |es| es.len == t.tuple.len and for (es, t.tuple) |a, b| (if (!matchTarget(ta, a, b, binds)) break false) else true,
            else => ta.sameMono(pat, ty),
        };
    }

    pub fn sameTypes(self: *const TypeArena, a: []const MonoTypeId, b: []const MonoTypeId) bool {
        if (a.len != b.len) return false;
        for (a, b) |l, r| if (!self.sameMono(l, r)) return false;
        return true;
    }

    pub fn addMono(self: *TypeArena, gpa: std.mem.Allocator, ty: MonoType) !MonoTypeId {
        switch (ty) {
            .unit => return .unit,
            .never => return .never,
            .bool_ty => return .bool_ty,
            .char_ty => return .char_ty,
            .str_ty => return .str_ty,
            .err_ty => return .err_ty,
            .int_ty => |it| {
                if (it.is_ptr_sized) return if (it.signed) .isize_ty else .usize_ty;
                if (!it.signed and it.bits == 8) return .u8_ty;
                if (it.bits == 32) return if (it.signed) .i32_ty else .u32_ty;
                if (it.bits == 64) return if (it.signed) .i64_ty else .u64_ty;
            },
            else => {},
        }
        const id: MonoTypeId = @fromBackingInt(@intCast(@as(u32, @intCast(self.monos.items.len))));
        try self.monos.append(gpa, ty);
        return id;
    }

    pub fn getMono(self: *const TypeArena, id: MonoTypeId) MonoType {
        return self.monos.items[id.index()];
    }
    pub fn getTypeDef(self: *const TypeArena, id: TypeDefId) *const TypeDef {
        return &self.type_defs.items[id.index()];
    }
    pub fn getTypeDefMut(self: *TypeArena, id: TypeDefId) *TypeDef {
        return &self.type_defs.items[id.index()];
    }
    pub fn getClosure(self: *const TypeArena, id: ClosureId) *const ClosureInfo {
        return &self.closures.items[id.index()];
    }

    pub fn addTypeDef(self: *TypeArena, gpa: std.mem.Allocator, def: TypeDef) !TypeDefId {
        var copy = def;
        copy.id = @fromBackingInt(@intCast(@as(u32, @intCast(self.type_defs.items.len))));
        try self.type_defs.append(gpa, copy);
        return copy.id;
    }
    pub fn addClosure(self: *TypeArena, gpa: std.mem.Allocator, info: ClosureInfo) !ClosureId {
        var copy = info;
        copy.id = @fromBackingInt(@intCast(@as(u32, @intCast(self.closures.items.len))));
        try self.closures.append(gpa, copy);
        return copy.id;
    }

    // Unsized arguments are valid only where every occurrence is behind indirection.
    pub fn needsSizedArg(self: *const TypeArena, def: *const TypeDef, index: usize) bool {
        if (def.builtin == .box_ty) return false;
        for (def.fields) |field| if (self.containsValueParam(field.ty, index)) return true;
        for (def.variants) |v| for (v.fields) |field| if (self.containsValueParam(field.ty, index)) return true;
        return false;
    }

    fn containsValueParam(self: *const TypeArena, ty: MonoTypeId, index: usize) bool {
        return switch (self.getMono(ty)) {
            .type_param => |p| p.index == index,
            .array => |ar| self.containsValueParam(ar.elem, index),
            .slice => |e| self.containsValueParam(e, index),
            .tuple => |es| for (es) |e| {
                if (self.containsValueParam(e, index)) break true;
            } else false,
            .named => |n| self.getTypeDef(n.def).builtin != .box_ty and for (n.args) |arg| {
                if (self.containsValueParam(arg, index)) break true;
            } else false,
            else => false,
        };
    }

    pub fn propsOf(self: *const TypeArena, id: MonoTypeId) TypeProps {
        return self.propsIn(null, id);
    }

    const Ancestor = struct { id: MonoTypeId, parent: ?*const Ancestor };

    fn propsIn(self: *const TypeArena, parent: ?*const Ancestor, id: MonoTypeId) TypeProps {
        // A recursive occurrence contributes no additional constraint.
        const here = Ancestor{ .id = id, .parent = parent };
        var stack = parent;
        if (self.getMono(id) == .named) {
            while (stack) |a| : (stack = a.parent) if (a.id == id) return TypeProps.all_copy;
            stack = &here;
        }
        return switch (self.getMono(id)) {
            .unit, .never, .bool_ty, .char_ty, .int_ty, .err_ty, .raw_ptr => TypeProps.all_copy,
            .str_ty => .{ .copy = true, .sized = false },
            .ref_ty => |r| switch (r.kind) {
                .shared => .{ .copy = true, .escape = false },
                .exclusive => .{ .escape = false },
                .out => .{ .discard = false, .escape = false },
            },
            .slice => |e| blk: {
                var p = self.propsIn(stack, e);
                p.sized = false;
                break :blk p;
            },
            .array => |a| self.propsIn(stack, a.elem),
            .tuple => |es| blk: {
                var p = TypeProps.all_copy;
                for (es) |e| p = p.combineField(self.propsIn(stack, e));
                break :blk p;
            },
            // Only a function pointer is known to capture nothing; any other callable may hold views of its environment.
            .fn_mono => |f| .{ .sized = f.callable != .dyn_fn, .copy = f.callable == .fn_ptr, .escape = f.callable == .fn_ptr or f.escape },
            .type_param => |tp| .{ .copy = tp.copy, .discard = !tp.allow_linear, .escape = !tp.allow_non_escape },
            .type_var => .{},
            // The environment's fields, with the owner's type arguments put in.
            .closure => |c| blk: {
                var p: TypeProps = .{};
                for (self.getClosure(c.id).field_types) |ft| p = p.combineNoCopy(self.propsIn(stack, self.closureArg(ft, c.args)));
                break :blk p;
            },
            .named => |n| blk: {
                const def = self.getTypeDef(n.def);
                var p: TypeProps = .{ .copy = def.derive_copy and !def.is_linear, .discard = !def.is_linear, .escape = !def.is_view };
                if (def.builtin == .box_ty) {
                    for (n.args) |a| p = p.combineNoCopy(self.propsIn(stack, a));
                    p.sized = true;
                    break :blk p;
                }
                // A field that is just a type parameter contributes through the matching argument below.
                // Only a bare parameter; one nested in a field type (`Box<t>`) still counts by its bounds.
                for (def.fields) |f| if (self.getMono(f.ty) != .type_param) {
                    p = p.combineField(self.propsIn(stack, f.ty));
                };
                for (def.variants) |v| for (v.fields) |f| if (self.getMono(f.ty) != .type_param) {
                    p = p.combineField(self.propsIn(stack, f.ty));
                };
                for (n.args, 0..) |a, i| {
                    const ap = self.propsIn(stack, a);
                    if (!ap.sized and self.needsSizedArg(def, i)) p.sized = false;
                    p.discard = p.discard and ap.discard;
                    p.escape = p.escape and ap.escape;
                    p.copy = p.copy and ap.copy;
                }
                break :blk p;
            },
        };
    }

    /// A closure environment field type with a bare owner type parameter replaced by its argument.
    /// A parameter nested in a field type (`&t`) keeps its bounds' props; mono substitutes fully.
    pub fn closureArg(self: *const TypeArena, ft: MonoTypeId, args: []const MonoTypeId) MonoTypeId {
        const m = self.getMono(ft);
        return if (m == .type_param and m.type_param.index < args.len) args[m.type_param.index] else ft;
    }

    pub fn autoDerefInner(self: *const TypeArena, ty: MonoTypeId) ?MonoTypeId {
        return switch (self.getMono(ty)) {
            .ref_ty => |r| r.inner,
            .named => |n| switch (self.getTypeDef(n.def).builtin) {
                .box_ty => if (n.args.len > 0) n.args[0] else null,
                else => null,
            },
            else => null,
        };
    }

    /// One method-receiver auto-deref step: like `autoDerefInner`, but an `&out` view is never read through.
    pub fn receiverDerefInner(self: *const TypeArena, ty: MonoTypeId) ?MonoTypeId {
        const m = self.getMono(ty);
        return if (m == .ref_ty and m.ref_ty.kind == .out) null else self.autoDerefInner(ty);
    }

    pub fn passModeOf(self: *const TypeArena, id: MonoTypeId) PassMode {
        return switch (self.getMono(id)) {
            .ref_ty => |r| switch (r.kind) {
                .shared => .shared_view,
                .exclusive => .mut_view,
                .out => .out_view,
            },
            else => .owned,
        };
    }
    pub fn isViewKind(self: *const TypeArena, id: MonoTypeId) bool {
        return self.propsOf(id).isViewKind();
    }
    pub fn isLinear(self: *const TypeArena, id: MonoTypeId) bool {
        return self.propsOf(id).usageGrade() == .linear;
    }
    pub fn isCopy(self: *const TypeArena, id: MonoTypeId) bool {
        return self.propsOf(id).copy;
    }
};

test "TypeArena derives Copy/Affine/Linear, Escape, and standard integer widths" {
    const gpa = std.testing.allocator;
    var arena = try TypeArena.init(gpa);
    defer arena.deinit(gpa);
    try std.testing.expect(arena.propsOf(.u32_ty).usageGrade() == .copy and arena.propsOf(.u32_ty).escape);
    const ref_u32 = try arena.addMono(gpa, .{ .ref_ty = .{ .kind = .shared, .inner = .u32_ty } });
    try std.testing.expect(arena.propsOf(ref_u32).usageGrade() == .copy and !arena.propsOf(ref_u32).escape);
    const mut_u32 = try arena.addMono(gpa, .{ .ref_ty = .{ .kind = .exclusive, .inner = .u32_ty } });
    try std.testing.expect(arena.propsOf(mut_u32).usageGrade() == .affine and !arena.propsOf(mut_u32).escape);
    const irq_def = try arena.addTypeDef(gpa, .{ .id = .none, .name = .empty, .kind = .struct_def, .is_linear = true });
    try std.testing.expect(arena.isLinear(try arena.addMono(gpa, .{ .named = .{ .def = irq_def, .args = &.{} } })));
    try std.testing.expect(IntType.parseName("u8") != null and IntType.parseName("i16") != null and IntType.parseName("u64") != null and IntType.parseName("usize") != null);
    try std.testing.expect(IntType.parseName("u3") == null and IntType.parseName("i12") == null);
}

test "type arguments resolve in the declaring owner and then the outer environment" {
    const gpa = std.testing.allocator;
    var arena = try TypeArena.init(gpa);
    defer arena.deinit(gpa);
    const p = try arena.addMono(gpa, .{ .type_param = .{ .owner = 1, .index = 0, .name = .empty } });
    const q = try arena.addMono(gpa, .{ .type_param = .{ .owner = 2, .index = 0, .name = .empty } });
    const outer = TypeEnv{ .owner = 1, .args = &.{.u64_ty} };
    const inner = TypeEnv{ .owner = 2, .args = &.{p}, .outer = &outer };
    try std.testing.expectEqual(MonoTypeId.u64_ty, TypeEnv.resolve(&arena, q, &inner).ty);
    const shadow = TypeEnv{ .owner = 2, .args = &.{.u8_ty}, .outer = &outer };
    try std.testing.expectEqual(MonoTypeId.u64_ty, TypeEnv.resolve(&arena, p, &shadow).ty);
}
