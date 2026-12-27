const std = @import("std");
const base = @import("mutual_base");
const types = @import("mutual_types");

const Span = base.Span;
const SymbolId = base.SymbolId;
const Csr = base.Csr;
const MonoTypeId = types.MonoTypeId;
const FnId = types.FnId;
const StaticId = types.StaticId;
const TypeDefId = types.TypeDefId;

pub const BlockId = enum(u32) {
    entry = 0,
    _,
    pub fn index(self: BlockId) usize {
        return @backingInt(self);
    }
};
pub const NirLocalId = enum(u32) {
    none = std.math.maxInt(u32),
    _,
    pub fn index(self: NirLocalId) usize {
        return @backingInt(self);
    }
    pub fn from(i: usize) NirLocalId {
        return @fromBackingInt(@intCast(@as(u32, @intCast(i))));
    }
};
pub const OriginVarId = enum(u32) {
    none = std.math.maxInt(u32),
    _,
    pub fn index(self: OriginVarId) usize {
        return @backingInt(self);
    }
};
pub const StmtPoint = u32;

pub const PlaceRoot = union(enum) {
    local: NirLocalId,
    static_var: StaticId,
    pub fn eql(a: PlaceRoot, b: PlaceRoot) bool {
        return std.meta.eql(a, b);
    }
};

pub const Projection = union(enum) {
    /// `variant` names the enum variant whose payload holds the field (0 for structs and tuples).
    /// Only code generation reads it: analyses treat a payload field like any other field.
    field: struct { index: u16, variant: u16 = 0 },
    /// The local holding the index value. Analyses treat every index as the same element.
    index: NirLocalId,
    deref,
    pub fn eql(a: Projection, b: Projection) bool {
        if (a == .index and b == .index) return true;
        if (a == .field and b == .field) return a.field.index == b.field.index;
        return std.meta.eql(a, b);
    }
};

pub const Place = struct {
    root: PlaceRoot,
    projs: []const Projection = &.{},

    pub fn local(id: NirLocalId) Place {
        return .{ .root = .{ .local = id } };
    }
    pub fn staticVar(id: StaticId) Place {
        return .{ .root = .{ .static_var = id } };
    }

    pub fn eql(a: Place, b: Place) bool {
        if (!a.root.eql(b.root) or a.projs.len != b.projs.len) return false;
        for (a.projs, b.projs) |pa, pb| if (!pa.eql(pb)) return false;
        return true;
    }

    pub fn overlaps(a: Place, b: Place) bool {
        if (!a.root.eql(b.root)) return false;
        const n = @min(a.projs.len, b.projs.len);
        for (a.projs[0..n], b.projs[0..n]) |pa, pb| if (!pa.eql(pb)) return false;
        return true;
    }
};

pub const NirLocal = struct {
    out_target: ?Place = null,
    id: NirLocalId,
    name: SymbolId,
    ty: MonoTypeId,
    usage: types.UsageGrade,
    is_view: bool,
    is_param: bool = false,
    param_index: u16 = 0,
    pass_mode: types.PassMode = .owned,
    is_mut: bool = false,
    address_taken: bool = false,
    /// Read-only copy bound for a `match` guard; it owns nothing and must not be moved.
    guard_binder: bool = false,
    has_drop: bool = false,
    origin_var: OriginVarId = .none,
    component_origins: []const OriginVarId = &.{},
    content_origin_var: OriginVarId = .none,
    span: Span = Span.dummy,
};

pub const ConstVal = union(enum) { unit, int: u64, bool_val: bool, char_val: u21, str_val: []const u8 };

pub const Operand = union(enum) {
    constant: ConstVal,
    copy: Place,
    move: Place,
    pub fn place(self: Operand) ?Place {
        return switch (self) {
            .copy, .move => |p| p,
            .constant => null,
        };
    }
};

pub const BinOp = enum { add, add_wrap, add_sat, sub, sub_wrap, sub_sat, mul, mul_wrap, div, rem, eq, ne, lt, le, gt, ge, bit_and, bit_or, bit_xor, shl, shr };
pub const UnOp = enum { neg, not };
pub const BorrowKind = enum { shared, exclusive, out };

pub const Rvalue = union(enum) {
    use: Operand,
    binary: struct { operand_ty: MonoTypeId = .u64_ty, op: BinOp, lhs: Operand, rhs: Operand },
    unary: struct { operand_ty: MonoTypeId = .u64_ty, op: UnOp, operand: Operand },
    borrow: struct { kind: BorrowKind, place: Place, two_phase: bool = false },
    reborrow: struct { kind: BorrowKind, source_view: NirLocalId, place: Place },
    /// A closure value's `body` is the function its calls run (an instance index after monomorphisation).
    aggregate: struct { type_def: TypeDefId = .none, variant_index: u16 = 0, fields: []const Operand, is_view_struct: bool = false, is_closure: bool = false, body: FnId = .none },
    /// A named function used as a value (a `fn` pointer); an instance index after monomorphisation.
    fn_ref: struct { fn_id: FnId, type_args: []const MonoTypeId = &.{} },
    box_new: struct { inner: Operand, type_def: TypeDefId = .none },
    mmio_read: Place,
    len_of: Place,

    pub fn forOperands(self: Rvalue, ctx: anytype, comptime cb: anytype) @typeInfo(@TypeOf(cb)).@"fn".return_type.? {
        const is_err = @typeInfo(@typeInfo(@TypeOf(cb)).@"fn".return_type.?) == .error_union;
        switch (self) {
            .use => |op| if (is_err) try cb(ctx, op) else cb(ctx, op),
            .binary => |b| if (is_err) {
                try cb(ctx, b.lhs);
                try cb(ctx, b.rhs);
            } else {
                cb(ctx, b.lhs);
                cb(ctx, b.rhs);
            },
            .unary => |u| if (is_err) try cb(ctx, u.operand) else cb(ctx, u.operand),
            .aggregate => |ag| for (ag.fields) |op| if (is_err) try cb(ctx, op) else cb(ctx, op),
            .box_new => |bn| if (is_err) try cb(ctx, bn.inner) else cb(ctx, bn.inner),
            else => {},
        }
    }
};

/// `int_*`: integer conversions; the source and target widths are the argument's and the destination's types.
pub const IntrinsicKind = enum { panic_abort, vec_push, mmio_write, int_widen, int_narrow, int_wrap };
pub const CallCallee = union(enum) {
    direct: FnId,
    /// A call through a function value kept at `place` (a `fn` pointer, a `dyn`, or a value whose type is
    /// a type parameter with an arrow bound). `kind` is how the call uses the value (rule 33): `fn_shared`
    /// reads it, `fn_mut` uses it exclusively, `fn_once` consumes it. The value itself says what runs: a
    /// `fn_ref` or a closure aggregate (whose `body` monomorphisation resolved).
    value: struct { place: Place, kind: types.FnTraitKind },
    intrinsic: IntrinsicKind,

    /// The local holding the function value being called, if the call goes through one.
    pub fn local(self: CallCallee, f: *const NirFn) ?NirLocalId {
        _ = f;
        return switch (self) {
            .value => |v| if (v.place.root == .local) v.place.root.local else null,
            .direct, .intrinsic => null,
        };
    }
};

pub const StmtKind = union(enum) {
    assign: struct { dest: Place, rvalue: Rvalue, ssa_origin: OriginVarId = .none },
    activate_two_phase: NirLocalId,
    call: struct { callee: CallCallee, type_args: []const MonoTypeId = &.{}, args: []const Operand, dest: Place, dest_origin: OriginVarId = .none },
    drop: struct { local: NirLocalId },
    scope_end: NirLocalId,
    box_unbox: struct { src: NirLocalId, dest: NirLocalId, type_def: TypeDefId = .none, implicit: bool = false },
    nop,
};

pub const Stmt = struct { point: StmtPoint = 0, span: Span = Span.dummy, kind: StmtKind };

pub const TerminatorKind = union(enum) {
    goto: BlockId,
    branch: struct { cond: Operand, then_bb: BlockId, else_bb: BlockId },
    switch_int: struct { discr: Operand, discr_ty: MonoTypeId = .u64_ty, values: []const u64, targets: []BlockId, otherwise: BlockId },
    return_val: ?Operand,
    tail_call: struct { callee: CallCallee, type_args: []const MonoTypeId = &.{}, args: []const Operand },
    abort,
};

pub const Terminator = struct { point: StmtPoint = 0, span: Span = Span.dummy, kind: TerminatorKind };
pub const BasicBlock = struct { id: BlockId, stmts: []Stmt = &.{}, terminator: Terminator };
pub const NirStatic = struct { id: StaticId, name: SymbolId, ty: MonoTypeId, is_pub: bool, init_val: ConstVal = .{ .int = 0 }, span: Span = Span.dummy };

pub const NirFn = struct {
    id: FnId,
    name: SymbolId,
    span: Span,
    is_pub: bool = false,
    is_extern: bool = false,
    has_body: bool = false,
    field_paths: []const Place = &.{},
    generic_param_count: u16 = 0,
    param_count: u16 = 0,
    ret_type: MonoTypeId = .unit,
    ret_is_view: bool = false,
    declared_bounds: types.DeclaredBounds = .{},
    /// A closure body: how it receives its environment (parameter 0), `none` when it captures nothing.
    env: enum { none, shared, exclusive, owned } = .none,
    is_closure_body: bool = false,
    /// The closure is placed where only a callable bound, `dyn` or `fn` type is known, so callers cannot
    /// see its body: it must not return a borrow of its own environment (rule 37). `env_views[i]`: field
    /// `i` of the environment holds a capture by view (what it points to lives outside the closure).
    in_bound: bool = false,
    env_views: []const bool = &.{},
    env_names: []const SymbolId = &.{},
    locals: []NirLocal = &.{},
    blocks: []BasicBlock = &.{},
    succ_csr: Csr(u32) = .{},
    pred_csr: Csr(u32) = .{},
    origin_var_count: u32 = 0,
    point_count: u32 = 0,

    pub fn deinit(self: *NirFn, gpa: std.mem.Allocator) void {
        if (self.locals.len > 0) gpa.free(self.locals);
        for (self.blocks) |*b| if (b.stmts.len > 0) gpa.free(b.stmts);
        if (self.blocks.len > 0) gpa.free(self.blocks);
        self.succ_csr.deinit(gpa);
        self.pred_csr.deinit(gpa);
    }

    pub fn isGuardBinder(self: *const NirFn, p: Place) bool {
        return p.root == .local and p.projs.len == 0 and self.getLocal(p.root.local).guard_binder;
    }

    pub fn getLocal(self: *const NirFn, id: NirLocalId) *const NirLocal {
        return &self.locals[id.index()];
    }
    pub fn param(self: *const NirFn, i: usize) *const NirLocal {
        return &self.locals[i];
    }
};

pub const ResolvedPlace = struct { ty: MonoTypeId, type_args: []const MonoTypeId = &.{} };

pub fn derefType(arena: *const types.TypeArena, ty: MonoTypeId) ?MonoTypeId {
    return switch (arena.getMono(ty)) {
        .ref_ty => |r| r.inner,
        .raw_ptr => |p| p.inner,
        .named => |n| blk: {
            const bk = arena.getTypeDef(n.def).builtin;
            break :blk if ((bk == .box_ty or bk == .mmio_ty or bk == .reg_ty) and n.args.len >= 1) n.args[0] else null;
        },
        else => null,
    };
}

pub fn stepProjection(arena: *const types.TypeArena, cur: ResolvedPlace, proj: Projection) ?ResolvedPlace {
    var ty = cur.ty;
    var args = cur.type_args;
    return switch (proj) {
        .deref => switch (arena.getMono(ty)) {
            .ref_ty => |r| .{ .ty = r.inner, .type_args = args },
            .raw_ptr => |p| .{ .ty = p.inner, .type_args = args },
            else => .{ .ty = derefType(arena, ty) orelse return null },
        },
        .field => |fd| blk: {
            const fi = fd.index;
            while (true) switch (arena.getMono(ty)) {
                .ref_ty => |r| ty = r.inner,
                .named => |n| {
                    const bk = arena.getTypeDef(n.def).builtin;
                    if ((bk == .box_ty or bk == .mmio_ty) and n.args.len >= 1) {
                        ty = n.args[0];
                        args = &.{};
                    } else break;
                },
                else => break,
            };
            switch (arena.getMono(ty)) {
                .tuple => |es| break :blk if (fi < es.len) .{ .ty = es[fi], .type_args = args } else null,
                // A closure's environment is laid out like a tuple of its capture fields.
                .closure => |c| {
                    const fts = arena.getClosure(c.id).field_types;
                    break :blk if (fi < fts.len) .{ .ty = arena.closureArg(fts[fi], c.args), .type_args = c.args } else null;
                },
                .named => |n| {
                    const td = arena.getTypeDef(n.def);
                    if (fi >= td.fields.len) break :blk null;
                    var ft = td.fields[fi].ty;
                    var fa = n.args;
                    if (arena.getMono(ft) == .type_param and arena.getMono(ft).type_param.index < fa.len) {
                        ft = fa[arena.getMono(ft).type_param.index];
                        fa = &.{};
                    }
                    break :blk .{ .ty = ft, .type_args = fa };
                },
                else => break :blk null,
            }
        },
        .index => switch (arena.getMono(ty)) {
            .slice => |e| .{ .ty = e, .type_args = args },
            .array => |a| .{ .ty = a.elem, .type_args = args },
            .named => |n| if (arena.getTypeDef(n.def).builtin == .vec_ty and n.args.len >= 1) .{ .ty = n.args[0] } else null,
            else => null,
        },
    };
}

/// A trait method declaration and the instance methods monomorphisation may call in its place.
/// An instance's trait arguments may mention its `impl_params` type parameters.
pub const Dispatch = struct {
    decl: FnId,
    trait_params: u16,
    cands: []const struct { args: []const MonoTypeId, impl_params: []const types.GenericParamDef, method: FnId },
};

pub const NirModule = struct {
    type_arena: ?*const types.TypeArena = null,
    fns: std.ArrayList(NirFn) = .empty,
    dispatch: []const Dispatch = &.{},
    statics: std.ArrayList(NirStatic) = .empty,
    call_graph_csr: Csr(u32) = .{},
    arena: std.heap.ArenaAllocator,

    pub fn init(gpa: std.mem.Allocator) NirModule {
        return .{ .arena = std.heap.ArenaAllocator.init(gpa) };
    }

    pub fn deinit(self: *NirModule, gpa: std.mem.Allocator) void {
        for (self.fns.items) |*f| f.deinit(gpa);
        self.fns.deinit(gpa);
        self.statics.deinit(gpa);
        self.call_graph_csr.deinit(gpa);
        self.arena.deinit();
    }

    pub fn getFn(self: *const NirModule, id: FnId) *const NirFn {
        return &self.fns.items[id.index()];
    }
    pub fn rootType(self: *const NirModule, f: *const NirFn, p: Place) MonoTypeId {
        return switch (p.root) {
            .local => |l| f.getLocal(l).ty,
            .static_var => |s| self.statics.items[s.index()].ty,
        };
    }
    pub fn resolvePlace(self: *const NirModule, arena: *const types.TypeArena, f: *const NirFn, p: Place) ?ResolvedPlace {
        var cur = ResolvedPlace{ .ty = self.rootType(f, p) };
        for (p.projs) |proj| cur = stepProjection(arena, cur, proj) orelse return null;
        return cur;
    }
    pub fn placeType(self: *const NirModule, arena: *const types.TypeArena, f: *const NirFn, p: Place) MonoTypeId {
        var cur = ResolvedPlace{ .ty = self.rootType(f, p) };
        for (p.projs) |proj| cur = stepProjection(arena, cur, proj) orelse cur;
        return cur.ty;
    }
};

test "Place prefix overlap semantics match design doc" {
    const x = Place.local(NirLocalId.from(0));
    const xa = Place{ .root = .{ .local = NirLocalId.from(0) }, .projs = &.{.{ .field = .{ .index = 0 } }} };
    const xb = Place{ .root = .{ .local = NirLocalId.from(0) }, .projs = &.{.{ .field = .{ .index = 1 } }} };
    const xi = Place{ .root = .{ .local = NirLocalId.from(0) }, .projs = &.{.{ .index = NirLocalId.from(2) }} };
    const xj = Place{ .root = .{ .local = NirLocalId.from(0) }, .projs = &.{.{ .index = NirLocalId.from(3) }} };
    const y = Place.local(NirLocalId.from(1));
    try std.testing.expect(x.overlaps(xa) and xa.overlaps(x) and !xa.overlaps(xb) and x.overlaps(xi) and xi.overlaps(xi) and xi.overlaps(xj) and !x.overlaps(y));
}
