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

pub const BlockId = enum(u32) { entry = 0, _, pub fn index(self: BlockId) usize { return @backingInt(self); } };
pub const NirLocalId = enum(u32) { none = std.math.maxInt(u32), _, pub fn index(self: NirLocalId) usize { return @backingInt(self); } };
pub const OriginVarId = enum(u32) { none = std.math.maxInt(u32), _, pub fn index(self: OriginVarId) usize { return @backingInt(self); } };
pub const StmtPoint = u32;

pub const PlaceRoot = union(enum) {
    local: NirLocalId,
    static_var: StaticId,
    pub fn eql(a: PlaceRoot, b: PlaceRoot) bool { return std.meta.eql(a, b); }
};

pub const Projection = union(enum) {
    field: u16,
    index,
    deref,
    pub fn eql(a: Projection, b: Projection) bool { return std.meta.eql(a, b); }
};

pub const Place = struct {
    root: PlaceRoot,
    projs: []const Projection = &.{},

    pub fn local(id: NirLocalId) Place { return .{ .root = .{ .local = id } }; }
    pub fn staticVar(id: StaticId) Place { return .{ .root = .{ .static_var = id } }; }

    pub fn eql(a: Place, b: Place) bool {
        if (!a.root.eql(b.root) or a.projs.len != b.projs.len) return false;
        for (a.projs, b.projs) |pa, pb| if (!pa.eql(pb)) return false;
        return true;
    }

    pub fn overlaps(a: Place, b: Place) bool {
        if (!a.root.eql(b.root)) return false;
        for (a.projs[0..@min(a.projs.len, b.projs.len)], b.projs[0..@min(a.projs.len, b.projs.len)]) |pa, pb|
            if (!pa.eql(pb)) return false;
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
    has_drop: bool = false,
    origin_var: OriginVarId = .none,
    component_origins: []const OriginVarId = &.{},
    content_origin_var: OriginVarId = .none,
    span: Span = Span.dummy,
};

pub const ConstVal = union(enum) { unit, int: u64, bool_val: bool, char_val: u8, str_val: SymbolId };

pub const Operand = union(enum) {
    constant: ConstVal,
    copy: Place,
    move: Place,

    pub fn place(self: Operand) ?Place {
        return switch (self) { .copy, .move => |p| p, .constant => null };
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
    aggregate: struct { type_def: TypeDefId = .none, variant_index: u16 = 0, fields: []const Operand, is_view_struct: bool = false, is_closure: bool = false },
    box_new: struct { inner: Operand, type_def: TypeDefId = .none },
    mmio_read: Place,
    len_of: Place,
};

pub const IntrinsicKind = enum { panic_abort, vec_push, mmio_write };
pub const CallCallee = union(enum) { direct: FnId, indirect_param: u16, indirect_local: NirLocalId, intrinsic: IntrinsicKind };

pub const StmtKind = union(enum) {
    assign: struct { dest: Place, rvalue: Rvalue, ssa_origin: OriginVarId = .none },
    activate_two_phase: NirLocalId,
    call: struct { callee: CallCallee, type_args: []const MonoTypeId = &.{}, args: []const Operand, dest: Place, dest_origin: OriginVarId = .none },
    drop: struct { local: NirLocalId },
    scope_end: NirLocalId,
    box_unbox: struct { src: NirLocalId, dest: NirLocalId, type_def: TypeDefId = .none },
    nop,
};

pub const Stmt = struct { point: StmtPoint = 0, span: Span = Span.dummy, kind: StmtKind };

pub const TerminatorKind = union(enum) {
    goto: BlockId,
    branch: struct { cond: Operand, then_bb: BlockId, else_bb: BlockId },
    switch_int: struct { discr: Operand, discr_ty: MonoTypeId = .u64_ty, values: []const u64, targets: []const BlockId, otherwise: BlockId },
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
    is_unsafe: bool = false,
    is_extern: bool = false,
    has_body: bool = false,
    field_paths: []const Place = &.{},
    generic_param_count: u16 = 0,
    param_count: u16 = 0,
    ret_type: MonoTypeId = .unit,
    ret_is_view: bool = false,
    declared_bounds: types.DeclaredBounds = .{},
    locals: []NirLocal = &.{},
    blocks: []BasicBlock = &.{},
    succ_csr: Csr(u32) = .{},
    pred_csr: Csr(u32) = .{},
    origin_var_count: u32 = 0,
    point_count: u32 = 0,
    return_local: NirLocalId = .none,

    pub fn deinit(self: *NirFn, gpa: std.mem.Allocator) void {
        if (self.locals.len > 0) gpa.free(self.locals);
        for (self.blocks) |*b| if (b.stmts.len > 0) gpa.free(b.stmts);
        if (self.blocks.len > 0) gpa.free(self.blocks);
        self.succ_csr.deinit(gpa);
        self.pred_csr.deinit(gpa);
    }

    pub fn getLocal(self: *const NirFn, id: NirLocalId) *const NirLocal { return &self.locals[id.index()]; }
};

pub const NirModule = struct {
    type_arena: ?*const types.TypeArena = null,
    trait_names: std.AutoHashMapUnmanaged(types.TraitDefId, SymbolId) = .empty,
    fns: std.ArrayList(NirFn) = .empty,
    statics: std.ArrayList(NirStatic) = .empty,
    call_graph_csr: Csr(u32) = .{},
    fn_values: std.AutoHashMapUnmanaged(FnId, void) = .empty,
    arena: std.heap.ArenaAllocator,

    pub fn init(gpa: std.mem.Allocator) NirModule { return .{ .arena = std.heap.ArenaAllocator.init(gpa) }; }

    pub fn deinit(self: *NirModule, gpa: std.mem.Allocator) void {
        for (self.fns.items) |*f| f.deinit(gpa);
        self.fns.deinit(gpa);
        self.statics.deinit(gpa);
        self.trait_names.deinit(gpa);
        self.call_graph_csr.deinit(gpa);
        self.arena.deinit();
    }

    pub fn getFn(self: *const NirModule, id: FnId) *const NirFn { return &self.fns.items[id.index()]; }
    pub fn getFnMut(self: *NirModule, id: FnId) *NirFn { return &self.fns.items[id.index()]; }
};

test "Place prefix overlap semantics match design doc" {
    const x = Place.local(@fromBackingInt(@intCast(0)));
    const xa = Place{ .root = .{ .local = @fromBackingInt(@intCast(0)) }, .projs = &.{.{ .field = 0 }} };
    const xb = Place{ .root = .{ .local = @fromBackingInt(@intCast(0)) }, .projs = &.{.{ .field = 1 }} };
    const xi = Place{ .root = .{ .local = @fromBackingInt(@intCast(0)) }, .projs = &.{.index} };
    const y = Place.local(@fromBackingInt(@intCast(1)));
    try std.testing.expect(x.overlaps(xa) and xa.overlaps(x) and !xa.overlaps(xb) and x.overlaps(xi) and xi.overlaps(xi) and !x.overlaps(y));
}
