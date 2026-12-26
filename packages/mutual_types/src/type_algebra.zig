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
pub const BuiltinTypeKind = enum(u8) { none, box_ty, vec_ty, option_ty, result_ty, reg_ty, mmio_ty, irq_lock_ty, mutex_ty, atomic_ty };

pub const TypeProps = packed struct {
    copy: bool = false,
    discard: bool = true,
    escape: bool = true,
    send: bool = true,
    share: bool = true,
    pub const all_copy: TypeProps = .{ .copy = true };
    pub fn usageGrade(self: TypeProps) UsageGrade {
        return if (!self.discard) .linear else if (self.copy) .copy else .affine;
    }
    pub fn isViewKind(self: TypeProps) bool {
        return !self.escape;
    }
    pub fn combineField(self: TypeProps, f: TypeProps) TypeProps {
        return .{ .copy = self.copy and f.copy, .discard = self.discard and f.discard, .escape = self.escape and f.escape, .send = self.send and f.send, .share = self.share and f.share };
    }
    pub fn combineNoCopy(self: TypeProps, f: TypeProps) TypeProps {
        return .{ .copy = false, .discard = self.discard and f.discard, .escape = self.escape and f.escape, .send = self.send and f.send, .share = self.share and f.share };
    }
};

pub const CallableBound = struct { kind: FnTraitKind, params: []const MonoTypeId, ret: MonoTypeId };
/// `trait_bounds` names the traits (user traits and `Ord`) an argument must implement.
pub const GenericParamDef = struct { name: SymbolId, require_discard: bool = true, require_escape: bool = true, require_copy: bool = false, require_send: bool = false, require_share: bool = false, callable_bound: ?CallableBound = null, trait_bounds: []const SymbolId = &.{} };
pub const FieldDef = struct { is_pub: bool = true, name: SymbolId, ty: MonoTypeId };
pub const VariantDef = struct { name: SymbolId, fields: []const FieldDef };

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
    builtin: BuiltinTypeKind = .none,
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
    /// `copy`/`send`/`share` are set only by a declared bound; an unbounded parameter promises none of them.
    type_param: struct { owner: u32, index: u32, name: SymbolId, allow_non_escape: bool = false, allow_linear: bool = false, copy: bool = false, send: bool = false, share: bool = false },
    named: struct { def: TypeDefId, args: []const MonoTypeId },
    ref_ty: struct { kind: RefKind, inner: MonoTypeId },
    raw_ptr: struct { is_mut: bool, inner: MonoTypeId },
    slice: MonoTypeId,
    array: struct { elem: MonoTypeId, len: u64 },
    tuple: []const MonoTypeId,
    fn_mono: struct { is_unsafe: bool = false, kind: FnTraitKind = .fn_shared, callable: CallableKind = .fn_ptr, params: []const MonoTypeId, ret: MonoTypeId },
    closure: ClosureId,
};

pub const SubstEntry = struct { idx: u32, repl: MonoTypeId };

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
        if (map.len == 0 and bindings.len == 0) return id;
        var ty = self.getMono(id);
        switch (ty) {
            .type_param => |p| {
                for (map) |s| if (p.index == s.idx) return s.repl;
                return id;
            },
            .type_var => |v| return if (v.index() < bindings.len and bindings[v.index()] != null) self.substitute(gpa, bindings[v.index()].?, map, bindings) else id,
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
        return if (std.meta.eql(self.getMono(id), ty)) id else self.addMono(gpa, ty);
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

    pub fn propsOf(self: *const TypeArena, id: MonoTypeId) TypeProps {
        var stack: [33]MonoTypeId = undefined;
        return self.propsOfDepthIn(&stack, id, 0);
    }

    /// `stack[0..depth]` holds the named types being computed. Meeting one again is a recursive
    /// occurrence (`Box<J>` inside `J`), which adds no constraint of its own: it contributes the
    /// identity of `combineField`, so a recursive type is not unfolded once per path.
    fn propsOfDepthIn(self: *const TypeArena, stack: *[33]MonoTypeId, id: MonoTypeId, depth: u8) TypeProps {
        if (depth > 32) return .{};
        if (self.getMono(id) == .named) for (stack[0..depth]) |s| if (s == id) return TypeProps.all_copy;
        stack[depth] = id; // every level, so no slot is left over from a sibling
        return switch (self.getMono(id)) {
            .unit, .never, .bool_ty, .char_ty, .str_ty, .int_ty, .err_ty => TypeProps.all_copy,
            .raw_ptr => .{ .copy = true, .send = false, .share = false },
            .ref_ty => |r| switch (r.kind) {
                .shared => blk: {
                    const ip = self.propsOfDepthIn(stack, r.inner, depth + 1);
                    break :blk .{ .copy = true, .escape = false, .send = ip.share, .share = ip.share };
                },
                .exclusive => blk: {
                    const ip = self.propsOfDepthIn(stack, r.inner, depth + 1);
                    break :blk .{ .escape = false, .send = ip.send, .share = ip.share };
                },
                .out => .{ .discard = false, .escape = false, .send = false, .share = false },
            },
            .slice => |e| self.propsOfDepthIn(stack, e, depth + 1),
            .array => |a| self.propsOfDepthIn(stack, a.elem, depth + 1),
            .tuple => |es| blk: {
                var p = TypeProps.all_copy;
                for (es) |e| p = p.combineField(self.propsOfDepthIn(stack, e, depth + 1));
                break :blk p;
            },
            // Only a function pointer is known to capture nothing; any other callable may hold views of its environment.
            .fn_mono => |f| .{ .copy = f.callable == .fn_ptr, .escape = f.callable == .fn_ptr },
            .type_param => |tp| .{ .copy = tp.copy, .discard = !tp.allow_linear, .escape = !tp.allow_non_escape, .send = tp.send, .share = tp.share },
            .type_var => .{},
            .closure => |cid| blk: {
                const c = self.getClosure(cid);
                var p: TypeProps = .{ .escape = !c.captures_view };
                for (c.capture_types) |ct| p = p.combineNoCopy(self.propsOfDepthIn(stack, ct, depth + 1));
                break :blk p;
            },
            .named => |n| blk: {
                const def = self.getTypeDef(n.def);
                var p: TypeProps = .{ .copy = def.derive_copy and !def.is_linear and !def.is_pinned, .discard = !def.is_linear, .escape = !def.is_view };
                switch (def.builtin) {
                    .box_ty, .vec_ty => {
                        for (n.args) |a| p = p.combineNoCopy(self.propsOfDepthIn(stack, a, depth + 1));
                        break :blk p;
                    },
                    .irq_lock_ty, .mutex_ty, .atomic_ty => {
                        p.copy = false;
                        for (n.args) |a| {
                            const ap = self.propsOfDepthIn(stack, a, depth + 1);
                            const ok = if (def.builtin == .atomic_ty) ap.copy else ap.send;
                            p = .{ .copy = false, .discard = p.discard and ap.discard, .escape = p.escape and ap.escape, .send = p.send and ok, .share = p.share and ok };
                        }
                        break :blk p;
                    },
                    else => {},
                }
                // A field that is just a type parameter contributes through the matching argument below.
                // ponytail: only a bare parameter; one nested in a field type (`Box<t>`) still counts by its bounds.
                for (def.fields) |f| if (self.getMono(f.ty) != .type_param) {
                    p = p.combineField(self.propsOfDepthIn(stack, f.ty, depth + 1));
                };
                for (def.variants) |v| for (v.fields) |f| if (self.getMono(f.ty) != .type_param) {
                    p = p.combineField(self.propsOfDepthIn(stack, f.ty, depth + 1));
                };
                for (n.args) |a| {
                    const ap = self.propsOfDepthIn(stack, a, depth + 1);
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
