const std = @import("std");
const base = @import("mutual_base");
const syntax = @import("mutual_syntax");
const types = @import("mutual_types");
const resolve = @import("mutual_resolve");

const ExprId = syntax.ExprId;
const MonoTypeId = types.MonoTypeId;
const TypeDefId = types.TypeDefId;
const FnId = types.FnId;
const StaticId = types.StaticId;
const DefId = resolve.DefId;
const LocalId = resolve.LocalId;

pub const TypedFnInfo = struct {
    id: FnId,
    def_id: DefId,
    name: base.SymbolId,
    span: base.Span,
    is_pub: bool = false,
    is_unsafe: bool = false,
    is_extern: bool = false,
    is_method: bool = false,
    owner_type: TypeDefId = .none,
    generic_params: []const types.GenericParamDef = &.{},
    param_locals: []const LocalId = &.{},
    param_types: []const MonoTypeId = &.{},
    ret_type: MonoTypeId = .unit,
    declared_bounds: types.DeclaredBounds = .{},
    body: ?ExprId = null,
};

pub const TypedStaticInfo = struct {
    id: StaticId,
    def_id: DefId,
    name: base.SymbolId,
    span: base.Span,
    is_pub: bool = false,
    ty: MonoTypeId = .unit,
    init: ?ExprId = null,
};

pub const TraitImplInfo = struct { trait_id: types.TraitDefId, target_def: TypeDefId, span: base.Span };
pub const CaptureEntry = struct { local: LocalId, ty: MonoTypeId, mutated: bool, moved: bool };

pub const TypedModule = struct {
    type_arena: types.TypeArena,
    expr_types: []MonoTypeId = &.{},
    local_types: []MonoTypeId = &.{},
    receiver_borrows: std.AutoHashMapUnmanaged(ExprId, MonoTypeId) = .empty,
    implicit_borrows: std.AutoHashMapUnmanaged(ExprId, MonoTypeId) = .empty,
    mut_reborrow_exprs: std.AutoHashMapUnmanaged(ExprId, void) = .empty,
    method_targets: std.AutoHashMapUnmanaged(ExprId, FnId) = .empty,
    call_type_args: std.AutoHashMapUnmanaged(ExprId, []MonoTypeId) = .empty,
    expr_closure: std.AutoHashMapUnmanaged(ExprId, types.ClosureId) = .empty,
    closure_captures: std.AutoHashMapUnmanaged(types.ClosureId, []const CaptureEntry) = .empty,
    fns: std.ArrayList(TypedFnInfo) = .empty,
    statics: std.ArrayList(TypedStaticInfo) = .empty,
    trait_impls: std.ArrayList(TraitImplInfo) = .empty,
    def_to_typedef: std.AutoHashMapUnmanaged(DefId, TypeDefId) = .empty,
    def_to_trait: std.AutoHashMapUnmanaged(DefId, types.TraitDefId) = .empty,
    def_to_fn: std.AutoHashMapUnmanaged(DefId, FnId) = .empty,
    def_to_static: std.AutoHashMapUnmanaged(DefId, StaticId) = .empty,
    builtin_box: TypeDefId = .none,
    builtin_vec: TypeDefId = .none,
    builtin_option: TypeDefId = .none,
    builtin_result: TypeDefId = .none,
    builtin_reg: TypeDefId = .none,
    builtin_mmio: TypeDefId = .none,
    builtin_irq_lock: TypeDefId = .none,
    builtin_mutex: TypeDefId = .none,
    builtin_atomic: TypeDefId = .none,
    arena: std.heap.ArenaAllocator,

    pub fn deinit(self: *TypedModule, gpa: std.mem.Allocator) void {
        self.type_arena.deinit(gpa);
        if (self.expr_types.len > 0) gpa.free(self.expr_types);
        if (self.local_types.len > 0) gpa.free(self.local_types);
        self.expr_closure.deinit(gpa);
        self.call_type_args.deinit(gpa);
        self.receiver_borrows.deinit(gpa);
        self.implicit_borrows.deinit(gpa);
        self.mut_reborrow_exprs.deinit(gpa);
        self.method_targets.deinit(gpa);
        self.closure_captures.deinit(gpa);
        self.fns.deinit(gpa);
        self.statics.deinit(gpa);
        self.trait_impls.deinit(gpa);
        self.def_to_typedef.deinit(gpa);
        self.def_to_trait.deinit(gpa);
        self.def_to_fn.deinit(gpa);
        self.def_to_static.deinit(gpa);
        self.arena.deinit();
    }

    pub fn getFn(self: *const TypedModule, id: FnId) *const TypedFnInfo { return &self.fns.items[id.index()]; }
    pub fn getStatic(self: *const TypedModule, id: StaticId) *const TypedStaticInfo { return &self.statics.items[id.index()]; }
};
