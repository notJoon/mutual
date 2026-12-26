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
const EffectSet = types.EffectSet;
const DeclaredBounds = types.DeclaredBounds;
const PassMode = types.PassMode;
const UsageGrade = types.UsageGrade;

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
        return switch (a) {
            .local => |la| switch (b) {
                .local => |lb| la == lb,
                else => false,
            },
            .static_var => |sa| switch (b) {
                .static_var => |sb| sa == sb,
                else => false,
            },
        };
    }
};

pub const Projection = union(enum) {
    field: u16, // x.f
    index, // x[*] — all indices fold to [*] (design doc p. 8)
    deref, // *x

    pub fn eql(a: Projection, b: Projection) bool {
        return switch (a) {
            .field => |fa| switch (b) {
                .field => |fb| fa == fb,
                else => false,
            },
            .index => b == .index,
            .deref => b == .deref,
        };
    }
};

/// Memory place `x`, `x.f`, `x[*]`, `*x` (design doc p. 8-9).
pub const Place = struct {
    root: PlaceRoot,
    projs: []const Projection = &.{},

    pub fn local(id: NirLocalId) Place {
        return .{ .root = .{ .local = id }, .projs = &.{} };
    }

    pub fn staticVar(id: StaticId) Place {
        return .{ .root = .{ .static_var = id }, .projs = &.{} };
    }

    pub fn eql(a: Place, b: Place) bool {
        if (!a.root.eql(b.root) or a.projs.len != b.projs.len) return false;
        for (a.projs, b.projs) |pa, pb| {
            if (!pa.eql(pb)) return false;
        }
        return true;
    }

    /// Two places overlap iff they share the same root and one is a prefix of the other!
    /// `x.a` and `x.b` do NOT overlap; `x` and `x.a` DO overlap; `x` and `x[*]` DO overlap.
    pub fn overlaps(a: Place, b: Place) bool {
        if (!a.root.eql(b.root)) return false;
        const min_len = @min(a.projs.len, b.projs.len);
        for (0..min_len) |i| {
            if (!a.projs[i].eql(b.projs[i])) return false;
        }
        return true;
    }
};

pub const NirLocal = struct {
    out_target: ?Place = null,
    id: NirLocalId,
    name: SymbolId,
    ty: MonoTypeId,
    usage: UsageGrade,
    is_view: bool,
    is_param: bool = false,
    param_index: u16 = 0,
    pass_mode: PassMode = .owned,
    is_mut: bool = false,
    /// True if `&v` or `&mut v` is taken on this view local (shares one origin var, p. 8).
    address_taken: bool = false,
    /// View locals with destructors (lock guards) treat scope-end drop as a use (p. 9).
    has_drop: bool = false,
    /// Primary origin variable (for view-kind locals; `.none` for non-view locals)
    origin_var: OriginVarId = .none,
    /// Content origin variable for `&mut V` where `V` is view-kind (p. 6 & 9)
    content_origin_var: OriginVarId = .none,
    span: Span = Span.dummy,
};

pub const ConstVal = union(enum) {
    unit,
    int: u64,
    bool_val: bool,
    char_val: u8,
    str_val: SymbolId,
};

pub const Operand = union(enum) {
    constant: ConstVal,
    copy: Place,
    move: Place,
};

pub const BinOp = enum {
    add,
    add_wrap,
    add_sat,
    sub,
    sub_wrap,
    sub_sat,
    mul,
    mul_wrap,
    div,
    rem,
    eq,
    ne,
    lt,
    le,
    gt,
    ge,
    bit_and,
    bit_or,
    bit_xor,
    shl,
    shr,
};

pub const UnOp = enum {
    neg,
    not,
};

pub const BorrowKind = enum {
    shared,
    exclusive,
    out,
};

pub const Rvalue = union(enum) {
    use: Operand,
    binary: struct {
        operand_ty: types.MonoTypeId = .u64_ty,
        op: BinOp,
        lhs: Operand,
        rhs: Operand,
    },
    unary: struct {
        operand_ty: types.MonoTypeId = .u64_ty,
        op: UnOp,
        operand: Operand,
    },
    /// `v = &p`, `v = &mut p`, `v = &out p`
    borrow: struct {
        kind: BorrowKind,
        place: Place,
        /// Two-phase borrow reservation (activated at call site, p. 10)
        two_phase: bool = false,
    },
    /// `v = &(*w).f` reborrow
    reborrow: struct {
        kind: BorrowKind,
        source_view: NirLocalId,
        place: Place,
    },
    /// Construct struct/enum/view-struct/closure/tuple
    aggregate: struct {
        type_def: TypeDefId = .none,
        variant_index: u16 = 0,
        fields: []const Operand,
        is_view_struct: bool = false,
        is_closure: bool = false,
    },
    /// Heap box allocation (triggers `alloc` effect; candidate for cell reuse in Stage 6!)
    box_new: struct {
        inner: Operand,
        type_def: TypeDefId = .none,
    },
    /// Volatile MMIO read (`Reg<T, RO/RW>.read()`)
    mmio_read: Place,
    /// Slice/Vec length (`x.len()`)
    len_of: Place,
};

pub const CallCallee = union(enum) {
    direct: FnId,
    indirect_param: u16,
    indirect_local: NirLocalId,
    /// Builtin intrinsic calls that trigger effects or operations
    intrinsic: IntrinsicKind,
};

pub const IntrinsicKind = enum {
    alloc,
    dealloc,
    panic_abort,
    block_yield,
    irq_enable,
    vec_push,
    mmio_write,
    thread_spawn,
};

pub const StmtKind = union(enum) {
    /// `dest = rvalue`
    assign: struct {
        dest: Place,
        rvalue: Rvalue,
        /// For SSA view definitions, the specific OriginVarId written at this point
        ssa_origin: OriginVarId = .none,
    },
    /// Activate a previously two-phase reserved borrow right before a call
    activate_two_phase: NirLocalId,
    /// Function call `dest = callee(args...)`
    call: struct {
        callee: CallCallee,
        type_args: []const MonoTypeId = &.{},
        args: []const Operand,
        dest: Place,
        dest_origin: OriginVarId = .none,
    },
    /// Explicit destructor call (lowered at scope exit / defer / errdefer)
    drop: struct {
        local: NirLocalId,
    },
    /// Explicit scope end marker for local variable (checked in Phase 1 & Phase 4)
    scope_end: NirLocalId,
    /// Destructure unique Box<T> (marks cell as reuse candidate for Stage 6!)
    box_unbox: struct {
        src: NirLocalId,
        dest: NirLocalId,
        type_def: TypeDefId = .none,
    },
    /// Explicit noop
    nop,
};

pub const Stmt = struct {
    point: StmtPoint = 0,
    span: Span = Span.dummy,
    kind: StmtKind,
};

pub const TerminatorKind = union(enum) {
    goto: BlockId,
    branch: struct {
        cond: Operand,
        then_bb: BlockId,
        else_bb: BlockId,
    },
    switch_int: struct {
        discr: Operand,
        discr_ty: MonoTypeId = .u64_ty,
        values: []const u64,
        targets: []const BlockId,
        otherwise: BlockId,
    },
    return_val: ?Operand,
    tail_call: struct {
        callee: CallCallee,
        type_args: []const MonoTypeId = &.{},
        args: []const Operand,
    },
    abort,
};

pub const Terminator = struct {
    point: StmtPoint = 0,
    span: Span = Span.dummy,
    kind: TerminatorKind,
};

pub const BasicBlock = struct {
    id: BlockId,
    stmts: []Stmt = &.{},
    terminator: Terminator,
};

pub const NirStatic = struct {
    id: StaticId,
    name: SymbolId,
    ty: MonoTypeId,
    is_pub: bool,
    is_mut: bool,
    is_late: bool,
    init_val: ConstVal = .{ .int = 0 },
    span: Span = Span.dummy,
};

pub const ContextRootKind = enum {
    main_entry,
    interrupt_handler,
    thread_entry,
};

pub const ContextRoot = struct {
    fn_id: FnId,
    kind: ContextRootKind,
    irq_name: ?SymbolId = null,
};

/// A single NIR function in RPO CFG CSR form (design doc p. 8).
pub const NirFn = struct {
    id: FnId,
    name: SymbolId,
    span: Span,
    is_pub: bool = false,
    is_unsafe: bool = false,
    is_extern: bool = false,
    is_interrupt: bool = false,
    interrupt_name: ?SymbolId = null,
    has_body: bool = false,
    field_paths: []const Place = &.{},
    generic_param_count: u16 = 0,
    param_count: u16 = 0,
    ret_type: MonoTypeId = .unit,
    ret_is_view: bool = false,
    declared_bounds: DeclaredBounds = .{},

    locals: []NirLocal = &.{},
    /// Basic blocks strictly ordered in RPO (index 0 == entry)!
    blocks: []BasicBlock = &.{},
    /// CFG successor & predecessor edges as two CSRs (design doc p. 8)
    succ_csr: Csr(u32) = .{},
    pred_csr: Csr(u32) = .{},
    /// Total number of SSA origin variables allocated for this function
    origin_var_count: u32 = 0,
    /// Total sequential statement points across all RPO blocks
    point_count: u32 = 0,
    /// Return value local (if any)
    return_local: NirLocalId = .none,

    pub fn deinit(self: *NirFn, gpa: std.mem.Allocator) void {
        if (self.locals.len > 0) gpa.free(self.locals);
        for (self.blocks) |*b| {
            if (b.stmts.len > 0) gpa.free(b.stmts);
        }
        if (self.blocks.len > 0) gpa.free(self.blocks);
        self.succ_csr.deinit(gpa);
        self.pred_csr.deinit(gpa);
    }

    pub fn getLocal(self: *const NirFn, id: NirLocalId) *const NirLocal {
        return &self.locals[id.index()];
    }
};

/// Unchecked NIR Module produced by Layer 4 (`mutual_nir`).
/// Must pass through Layer 5 (`mutual_check`) to become a `CheckedNirModule`
/// before monomorphization or codegen!
pub const NirModule = struct {
    type_arena: ?*const types.TypeArena = null,
    trait_names: std.AutoHashMapUnmanaged(types.TraitDefId, base.SymbolId) = .empty,
    fns: std.ArrayList(NirFn) = .empty,
    statics: std.ArrayList(NirStatic) = .empty,
    context_roots: std.ArrayList(ContextRoot) = .empty,
    /// Module call graph as CSR: caller FnId -> callee FnId (design doc p. 11)
    call_graph_csr: Csr(u32) = .{},
    /// Functions used as values may have callers absent from the direct call graph.
    fn_values: std.AutoHashMapUnmanaged(FnId, void) = .empty,
    /// Arena for statement operand/projection slices
    arena: std.heap.ArenaAllocator,

    pub fn init(gpa: std.mem.Allocator) NirModule {
        return .{ .arena = std.heap.ArenaAllocator.init(gpa) };
    }

    pub fn deinit(self: *NirModule, gpa: std.mem.Allocator) void {
        for (self.fns.items) |*f| f.deinit(gpa);
        self.fns.deinit(gpa);
        self.statics.deinit(gpa);
        self.trait_names.deinit(gpa);
        self.context_roots.deinit(gpa);
        self.call_graph_csr.deinit(gpa);
        self.arena.deinit();
    }

    pub fn getFn(self: *const NirModule, id: FnId) *const NirFn {
        return &self.fns.items[id.index()];
    }

    pub fn getFnMut(self: *NirModule, id: FnId) *NirFn {
        return &self.fns.items[id.index()];
    }
};

test "Place prefix overlap semantics match design doc" {
    const x = Place.local(@fromBackingInt(@intCast(0)));
    const xa = Place{ .root = .{ .local = @fromBackingInt(@intCast(0)) }, .projs = &.{.{ .field = 0 }} };
    const xb = Place{ .root = .{ .local = @fromBackingInt(@intCast(0)) }, .projs = &.{.{ .field = 1 }} };
    const x_idx = Place{ .root = .{ .local = @fromBackingInt(@intCast(0)) }, .projs = &.{.index} };
    const y = Place.local(@fromBackingInt(@intCast(1)));

    try std.testing.expect(x.overlaps(xa));
    try std.testing.expect(xa.overlaps(x));
    try std.testing.expect(!xa.overlaps(xb)); // x.a and x.b do NOT overlap!
    try std.testing.expect(x.overlaps(x_idx));
    try std.testing.expect(x_idx.overlaps(x_idx));
    try std.testing.expect(!x.overlaps(y));
}
