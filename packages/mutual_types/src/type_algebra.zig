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

pub const TraitDefId = enum(u32) {
    none = std.math.maxInt(u32),
    _,
    pub fn index(self: TraitDefId) usize {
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
    bits: u16, // Standard widths: 8, 16, 32, 64
    is_ptr_sized: bool = false, // usize / isize

    pub fn eql(a: IntType, b: IntType) bool {
        return a.signed == b.signed and a.bits == b.bits and a.is_ptr_sized == b.is_ptr_sized;
    }

    pub fn parseName(name: []const u8) ?IntType {
        if (std.mem.eql(u8, name, "usize")) return .{ .signed = false, .bits = 64, .is_ptr_sized = true };
        if (std.mem.eql(u8, name, "isize")) return .{ .signed = true, .bits = 64, .is_ptr_sized = true };
        if (std.mem.eql(u8, name, "u8")) return .{ .signed = false, .bits = 8 };
        if (std.mem.eql(u8, name, "u16")) return .{ .signed = false, .bits = 16 };
        if (std.mem.eql(u8, name, "u32")) return .{ .signed = false, .bits = 32 };
        if (std.mem.eql(u8, name, "u64")) return .{ .signed = false, .bits = 64 };
        if (std.mem.eql(u8, name, "i8")) return .{ .signed = true, .bits = 8 };
        if (std.mem.eql(u8, name, "i16")) return .{ .signed = true, .bits = 16 };
        if (std.mem.eql(u8, name, "i32")) return .{ .signed = true, .bits = 32 };
        if (std.mem.eql(u8, name, "i64")) return .{ .signed = true, .bits = 64 };
        return null;
    }
};

pub const RefKind = enum(u8) {
    shared, // &T
    exclusive, // &mut T
    out, // &out T
};

pub const PassMode = enum(u8) {
    owned, // x: T
    shared_view, // x: &T
    mut_view, // x: &mut T
    out_view, // x: &out T
};

pub const UsageGrade = enum(u8) {
    copy,
    affine,
    linear,
};

/// Auto-derived structural marker properties (v0.1.0).
pub const TypeProps = packed struct {
    copy: bool = false,
    discard: bool = true,
    escape: bool = true,
    send: bool = true,
    share: bool = true,

    pub fn usageGrade(self: TypeProps) UsageGrade {
        if (!self.discard) return .linear;
        if (self.copy) return .copy;
        return .affine;
    }

    pub fn isViewKind(self: TypeProps) bool {
        return !self.escape;
    }

    pub fn combineField(self: TypeProps, field: TypeProps) TypeProps {
        return .{
            .copy = self.copy and field.copy,
            .discard = self.discard and field.discard,
            .escape = self.escape and field.escape,
            .send = self.send and field.send,
            .share = self.share and field.share,
        };
    }
};

pub const FnTraitKind = enum(u8) {
    fn_shared, // a -> b
    fn_mut, // mut a -> b
    fn_once, // once a -> b
};

pub const CallableKind = enum(u8) {
    fn_ptr, // fn (a -> b)
    impl_fn, // generic/closure callable
    dyn_fn, // dyn (a -> b)
};

pub const StructLayout = enum(u8) {
    default,
    @"extern",
};

pub const GenericParamDef = struct {
    name: SymbolId,
    /// Default bounds: Discard + Escape (relaxed via ?Discard, ?Escape).
    require_discard: bool = true,
    require_escape: bool = true,
    trait_bounds: []const TraitDefId = &.{},
    callable_bound: ?CallableBound = null,
};

pub const CallableBound = struct {
    kind: FnTraitKind,
    params: []const MonoTypeId,
    ret: MonoTypeId,
};

pub const FieldDef = struct {
    is_pub: bool = true,
    name: SymbolId,
    ty: MonoTypeId,
};

pub const VariantDef = struct {
    name: SymbolId,
    fields: []const FieldDef,
};

pub const TypeDefKind = enum(u8) {
    struct_def,
    enum_def,
};

pub const TypeDef = struct {
    id: TypeDefId,
    name: SymbolId,
    kind: TypeDefKind,
    is_pub: bool = false,
    is_view: bool = false,
    is_linear: bool = false,
    is_pinned: bool = false,
    derive_copy: bool = false,
    has_drop: bool = false,
    layout: StructLayout = .default,
    generic_params: []const GenericParamDef = &.{},
    fields: []const FieldDef = &.{},
    variants: []const VariantDef = &.{},
    /// For built-in containers like Box/Vec/Option/Result/Reg/Mmio/IrqLock
    builtin: BuiltinTypeKind = .none,
};

pub const BuiltinTypeKind = enum(u8) {
    none,
    box_ty,
    vec_ty,
    option_ty,
    result_ty,
    reg_ty,
    mmio_ty,
    irq_lock_ty,
    mutex_ty,
    atomic_ty,
};

pub const ClosureInfo = struct {
    id: ClosureId,
    kind: FnTraitKind,
    is_move: bool,
    captures_view: bool,
    param_types: []const MonoTypeId,
    ret_type: MonoTypeId,
    capture_types: []const MonoTypeId,
};

/// Rank-1 Monotype `τ`.
pub const MonoType = union(enum) {
    unit,
    never,
    bool_ty,
    char_ty,
    str_ty,
    int_ty: IntType,
    err_ty,
    type_var: TypeVarId,
    /// Bound generic parameter by positional index + name
    type_param: struct {
        index: u32,
        name: SymbolId,
        allow_non_escape: bool = false,
        allow_linear: bool = false,
    },
    named: struct {
        def: TypeDefId,
        args: []const MonoTypeId,
    },
    ref_ty: struct {
        kind: RefKind,
        inner: MonoTypeId,
    },
    raw_ptr: struct {
        is_mut: bool,
        inner: MonoTypeId,
    },
    slice: MonoTypeId,
    array: struct {
        elem: MonoTypeId,
        len: u64,
    },
    tuple: []const MonoTypeId,
    fn_mono: struct {
        is_unsafe: bool = false,
        kind: FnTraitKind = .fn_shared,
        callable: CallableKind = .fn_ptr,
        params: []const MonoTypeId,
        ret: MonoTypeId,
    },
    closure: ClosureId,
    assoc: struct {
        self_ty: MonoTypeId,
        trait_id: TraitDefId,
        name: SymbolId,
    },
};

pub const SubstEntry = struct { idx: u32, repl: MonoTypeId };

pub const TypeArena = struct {
    monos: std.ArrayList(MonoType) = .empty,
    type_defs: std.ArrayList(TypeDef) = .empty,
    closures: std.ArrayList(ClosureInfo) = .empty,
    /// Arena for variable-length slices owned by TypeArena
    slice_arena: std.heap.ArenaAllocator,

    pub fn init(gpa: std.mem.Allocator) !TypeArena {
        var self: TypeArena = .{
            .slice_arena = std.heap.ArenaAllocator.init(gpa),
        };
        errdefer self.deinit(gpa);

        // Pre-populate well-known MonoTypeIds matching enum ordinals 0..12
        const builtins = [_]MonoType{
            .unit,
            .never,
            .bool_ty,
            .char_ty,
            .str_ty,
            .{ .int_ty = .{ .signed = false, .bits = 64, .is_ptr_sized = true } }, // usize
            .{ .int_ty = .{ .signed = true, .bits = 64, .is_ptr_sized = true } }, // isize
            .{ .int_ty = .{ .signed = false, .bits = 8 } }, // u8
            .{ .int_ty = .{ .signed = false, .bits = 32 } }, // u32
            .{ .int_ty = .{ .signed = false, .bits = 64 } }, // u64
            .{ .int_ty = .{ .signed = true, .bits = 32 } }, // i32
            .{ .int_ty = .{ .signed = true, .bits = 64 } }, // i64
            .err_ty,
        };
        try self.monos.appendSlice(gpa, &builtins);
        return self;
    }

    pub fn deinit(self: *TypeArena, gpa: std.mem.Allocator) void {
        self.monos.deinit(gpa);
        self.type_defs.deinit(gpa);
        self.closures.deinit(gpa);
        self.slice_arena.deinit();
    }

    pub fn dupeSlice(self: *TypeArena, comptime T: type, items: []const T) ![]const T {
        if (items.len == 0) return &.{};
        return try self.slice_arena.allocator().dupe(T, items);
    }

    pub fn substitute(self: *TypeArena, gpa: std.mem.Allocator, id: MonoTypeId, map: []const SubstEntry, bindings: []const ?MonoTypeId) error{OutOfMemory}!MonoTypeId {
        if (map.len == 0 and bindings.len == 0) return id;
        var ty = self.getMono(id);
        switch (ty) {
            .type_param => |p| {
                for (map) |s| if (p.index == s.idx) return s.repl;
                return id;
            },
            .type_var => |v| {
                if (v.index() < bindings.len) if (bindings[v.index()]) |bound| return self.substitute(gpa, bound, map, bindings);
                return id;
            },
            inline .ref_ty, .raw_ptr => |*r| r.inner = try self.substitute(gpa, r.inner, map, bindings),
            .array => |*a| a.elem = try self.substitute(gpa, a.elem, map, bindings),
            .slice => |*e| e.* = try self.substitute(gpa, e.*, map, bindings),
            .named => |*n| n.args = try self.substituteList(gpa, n.args, map, bindings),
            .tuple => |*es| es.* = try self.substituteList(gpa, es.*, map, bindings),
            .fn_mono => |*f| {
                f.params = try self.substituteList(gpa, f.params, map, bindings);
                f.ret = try self.substitute(gpa, f.ret, map, bindings);
            },
            else => return id,
        }
        if (std.meta.eql(self.getMono(id), ty)) return id;
        return self.addMono(gpa, ty);
    }

    fn substituteList(self: *TypeArena, gpa: std.mem.Allocator, ids: []const MonoTypeId, map: []const SubstEntry, bindings: []const ?MonoTypeId) ![]const MonoTypeId {
        var next: ?[]MonoTypeId = null;
        for (ids, 0..) |id, i| {
            const ty = try self.substitute(gpa, id, map, bindings);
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
            .fn_mono => |f| f.is_unsafe == b.fn_mono.is_unsafe and f.kind == b.fn_mono.kind and f.callable == b.fn_mono.callable and self.sameTypes(f.params, b.fn_mono.params) and self.sameMono(f.ret, b.fn_mono.ret),
            .tuple => |es| self.sameTypes(es, b.tuple),
            else => std.meta.eql(a, b),
        };
    }

    pub fn sameTypes(self: *const TypeArena, a: []const MonoTypeId, b: []const MonoTypeId) bool {
        if (a.len != b.len) return false;
        for (a, b) |left, right| if (!self.sameMono(left, right)) return false;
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
                if (!it.signed and it.bits == 32) return .u32_ty;
                if (!it.signed and it.bits == 64) return .u64_ty;
                if (it.signed and it.bits == 32) return .i32_ty;
                if (it.signed and it.bits == 64) return .i64_ty;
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

    pub fn addTypeDef(self: *TypeArena, gpa: std.mem.Allocator, def: TypeDef) !TypeDefId {
        const id: TypeDefId = @fromBackingInt(@intCast(@as(u32, @intCast(self.type_defs.items.len))));
        var copy = def;
        copy.id = id;
        try self.type_defs.append(gpa, copy);
        return id;
    }

    pub fn getTypeDef(self: *const TypeArena, id: TypeDefId) *const TypeDef {
        return &self.type_defs.items[id.index()];
    }

    pub fn getTypeDefMut(self: *TypeArena, id: TypeDefId) *TypeDef {
        return &self.type_defs.items[id.index()];
    }

    pub fn addClosure(self: *TypeArena, gpa: std.mem.Allocator, info: ClosureInfo) !ClosureId {
        const id: ClosureId = @fromBackingInt(@intCast(@as(u32, @intCast(self.closures.items.len))));
        var copy = info;
        copy.id = id;
        try self.closures.append(gpa, copy);
        return id;
    }

    pub fn getClosure(self: *const TypeArena, id: ClosureId) *const ClosureInfo {
        return &self.closures.items[id.index()];
    }

    /// Derive structural TypeProps (Copy, Discard, Escape, Send, Share) from MonoType.
    pub fn propsOf(self: *const TypeArena, id: MonoTypeId) TypeProps {
        return self.propsOfDepth(id, 0);
    }

    fn propsOfDepth(self: *const TypeArena, id: MonoTypeId, depth: u8) TypeProps {
        if (depth > 32) return .{ .copy = false, .discard = true, .escape = true, .send = true, .share = true };
        return switch (self.getMono(id)) {
            .unit, .never, .bool_ty, .char_ty, .str_ty, .int_ty, .err_ty => .{
                .copy = true,
                .discard = true,
                .escape = true,
                .send = true,
                .share = true,
            },
            .raw_ptr => .{
                .copy = true,
                .discard = true,
                .escape = true,
                .send = false,
                .share = false,
            },
            .ref_ty => |r| switch (r.kind) {
                .shared => blk: {
                    const inner_p = self.propsOfDepth(r.inner, depth + 1);
                    break :blk .{
                        .copy = true,
                        .discard = true,
                        .escape = false,
                        .send = inner_p.share,
                        .share = inner_p.share,
                    };
                },
                .exclusive => blk: {
                    const inner_p = self.propsOfDepth(r.inner, depth + 1);
                    break :blk .{
                        .copy = false,
                        .discard = true,
                        .escape = false,
                        .send = inner_p.send,
                        .share = inner_p.share,
                    };
                },
                .out => .{
                    .copy = false,
                    .discard = false,
                    .escape = false,
                    .send = false,
                    .share = false,
                },
            },
            .slice => |elem| self.propsOfDepth(elem, depth + 1),
            .array => |arr| self.propsOfDepth(arr.elem, depth + 1),
            .tuple => |elems| blk: {
                var p: TypeProps = .{ .copy = true, .discard = true, .escape = true, .send = true, .share = true };
                for (elems) |e| p = p.combineField(self.propsOfDepth(e, depth + 1));
                break :blk p;
            },
            .fn_mono => |f| .{
                .copy = f.callable == .fn_ptr,
                .discard = true,
                .escape = true,
                .send = true,
                .share = true,
            },
            .type_param => |tp| .{
                .copy = false,
                .discard = !tp.allow_linear,
                .escape = !tp.allow_non_escape,
                .send = true,
                .share = true,
            },
            .type_var, .assoc => .{
                .copy = false,
                .discard = true,
                .escape = true,
                .send = true,
                .share = true,
            },
            .closure => |cid| blk: {
                const c = self.getClosure(cid);
                var p: TypeProps = .{
                    .copy = false,
                    .discard = true,
                    .escape = !c.captures_view,
                    .send = true,
                    .share = true,
                };
                for (c.capture_types) |ct| {
                    const cp = self.propsOfDepth(ct, depth + 1);
                    p.discard = p.discard and cp.discard;
                    p.escape = p.escape and cp.escape;
                    p.send = p.send and cp.send;
                    p.share = p.share and cp.share;
                }
                break :blk p;
            },
            .named => |n| blk: {
                const def = self.getTypeDef(n.def);
                var p: TypeProps = .{
                    .copy = def.derive_copy and !def.is_linear and !def.is_pinned,
                    .discard = !def.is_linear,
                    .escape = !def.is_view,
                    .send = true,
                    .share = true,
                };
                if (def.builtin == .box_ty or def.builtin == .vec_ty) {
                    p.copy = false;
                    for (n.args) |a| {
                        const ap = self.propsOfDepth(a, depth + 1);
                        p.discard = p.discard and ap.discard;
                        p.escape = p.escape and ap.escape;
                        p.send = p.send and ap.send;
                        p.share = p.share and ap.share;
                    }
                    break :blk p;
                }
                if (def.builtin == .irq_lock_ty or def.builtin == .mutex_ty) {
                    p.copy = false;
                    for (n.args) |a| {
                        const ap = self.propsOfDepth(a, depth + 1);
                        p.discard = p.discard and ap.discard;
                        p.escape = p.escape and ap.escape;
                        p.send = p.send and ap.send;
                        // A lock grants shared access across threads only if inner T is Send!
                        p.share = p.share and ap.send;
                    }
                    break :blk p;
                }
                if (def.builtin == .atomic_ty) {
                    p.copy = false;
                    for (n.args) |a| {
                        const ap = self.propsOfDepth(a, depth + 1);
                        p.discard = p.discard and ap.discard;
                        p.escape = p.escape and ap.escape;
                        p.send = p.send and ap.copy;
                        p.share = p.share and ap.copy;
                    }
                    break :blk p;
                }
                for (def.fields) |f| {
                    const fp = self.propsOfDepth(f.ty, depth + 1);
                    p.copy = p.copy and fp.copy;
                    p.discard = p.discard and fp.discard;
                    p.escape = p.escape and fp.escape;
                    p.send = p.send and fp.send;
                    p.share = p.share and fp.share;
                }
                for (def.variants) |v| {
                    for (v.fields) |f| {
                        const fp = self.propsOfDepth(f.ty, depth + 1);
                        p.copy = p.copy and fp.copy;
                        p.discard = p.discard and fp.discard;
                        p.escape = p.escape and fp.escape;
                        p.send = p.send and fp.send;
                        p.share = p.share and fp.share;
                    }
                }
                for (n.args) |a| {
                    const ap = self.propsOfDepth(a, depth + 1);
                    p.discard = p.discard and ap.discard;
                    p.escape = p.escape and ap.escape;
                    p.copy = p.copy and ap.copy;
                }
                break :blk p;
            },
        };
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

    try std.testing.expectEqual(UsageGrade.copy, arena.propsOf(.u32_ty).usageGrade());
    try std.testing.expect(arena.propsOf(.u32_ty).escape);

    const ref_u32 = try arena.addMono(gpa, .{ .ref_ty = .{ .kind = .shared, .inner = .u32_ty } });
    try std.testing.expectEqual(UsageGrade.copy, arena.propsOf(ref_u32).usageGrade());
    try std.testing.expect(!arena.propsOf(ref_u32).escape);

    const mut_u32 = try arena.addMono(gpa, .{ .ref_ty = .{ .kind = .exclusive, .inner = .u32_ty } });
    try std.testing.expectEqual(UsageGrade.affine, arena.propsOf(mut_u32).usageGrade());
    try std.testing.expect(!arena.propsOf(mut_u32).escape);

    const irq_def = try arena.addTypeDef(gpa, .{
        .id = .none,
        .name = .empty,
        .kind = .struct_def,
        .is_linear = true,
    });
    const irq_ty = try arena.addMono(gpa, .{ .named = .{ .def = irq_def, .args = &.{} } });
    try std.testing.expectEqual(UsageGrade.linear, arena.propsOf(irq_ty).usageGrade());
    try std.testing.expect(arena.isLinear(irq_ty));

    try std.testing.expect(IntType.parseName("u8") != null);
    try std.testing.expect(IntType.parseName("i16") != null);
    try std.testing.expect(IntType.parseName("u64") != null);
    try std.testing.expect(IntType.parseName("usize") != null);
    try std.testing.expect(IntType.parseName("u3") == null);
    try std.testing.expect(IntType.parseName("i12") == null);
}
