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

pub const Assumption = struct { ty: MonoTypeId, bounds: types.GenericParamDef, copy: bool };
const Call = struct { callee: FnId, args: []MonoTypeId, assumptions: []const Assumption };

pub const TypedFnInfo = struct {
    id: FnId,
    def_id: DefId,
    name: base.SymbolId,
    span: base.Span,
    is_pub: bool = false,
    is_extern: bool = false,
    is_instance_method: bool = false, // Instance implementation, never a lookup candidate.
    receiver: syntax.ast.Receiver = .none,
    impl_subject: ?MonoTypeId = null,
    assumptions: []const Assumption = &.{},
    impl_owner: ?TypeDefId = null,
    trait_method: ?FnId = null,
    /// A trait method declaration: callers through a bound reach it; monomorphisation calls the instance's method.
    dispatch: bool = false,
    generic_params: []const types.GenericParamDef = &.{},
    param_locals: []const LocalId = &.{},
    param_types: []const MonoTypeId = &.{},
    ret_type: MonoTypeId = .unit,
    declared_bounds: types.DeclaredBounds = .{},
    body: ?ExprId = null,
};

pub const TypedStaticInfo = struct { id: StaticId, def_id: DefId, name: base.SymbolId, span: base.Span, is_pub: bool = false, ty: MonoTypeId = .unit, init: ?ExprId = null };
/// One `instance Trait for Target`; `target` may mention the instance's own type parameters.
pub const TraitImplInfo = struct { trait: base.SymbolId, args: []const types.MonoTypeId, generics: []const types.GenericParamDef = &.{}, impl_def: DefId, span: base.Span };
pub const CaptureEntry = struct { local: LocalId, ty: MonoTypeId, mode: types.CaptureMode, store: ?base.Span };

pub const TypedModule = struct {
    type_arena: types.TypeArena,
    expr_types: []MonoTypeId = &.{},
    local_types: []MonoTypeId = &.{},
    receiver_borrows: std.AutoHashMapUnmanaged(ExprId, MonoTypeId) = .empty,
    implicit_borrows: std.AutoHashMapUnmanaged(ExprId, MonoTypeId) = .empty,
    for_elements: std.AutoHashMapUnmanaged(ExprId, MonoTypeId) = .empty,
    /// `&Scrutinee` for a `match` with guards: the scrutinee is held shared while a guard runs.
    guard_refs: std.AutoHashMapUnmanaged(ExprId, MonoTypeId) = .empty,
    mut_reborrow_exprs: std.AutoHashMapUnmanaged(ExprId, void) = .empty,
    method_targets: std.AutoHashMapUnmanaged(ExprId, struct { id: FnId, derefs: usize }) = .empty,
    call_type_args: std.AutoHashMapUnmanaged(ExprId, Call) = .empty,
    expr_closure: std.AutoHashMapUnmanaged(ExprId, types.ClosureId) = .empty,
    closure_captures: std.AutoHashMapUnmanaged(types.ClosureId, []const CaptureEntry) = .empty,
    /// An expression whose value is converted to the recorded type: a captureless closure to a `fn` pointer,
    /// or `&C`/`&mut C`/`Box<C>` of a callable `C` to the same pointer to `dyn`.
    coercions: std.AutoHashMapUnmanaged(ExprId, MonoTypeId) = .empty,
    fns: std.ArrayList(TypedFnInfo) = .empty,
    statics: std.ArrayList(TypedStaticInfo) = .empty,
    trait_impls: std.ArrayList(TraitImplInfo) = .empty,
    def_to_typedef: std.AutoHashMapUnmanaged(DefId, TypeDefId) = .empty,
    def_to_fn: std.AutoHashMapUnmanaged(DefId, FnId) = .empty,
    def_to_static: std.AutoHashMapUnmanaged(DefId, StaticId) = .empty,
    builtins: std.EnumArray(resolve.BuiltinKind, TypeDefId) = .initFill(.none),
    arena: std.heap.ArenaAllocator,

    pub fn deinit(self: *TypedModule, gpa: std.mem.Allocator) void {
        self.type_arena.deinit(gpa);
        if (self.expr_types.len > 0) gpa.free(self.expr_types);
        if (self.local_types.len > 0) gpa.free(self.local_types);
        self.expr_closure.deinit(gpa);
        self.call_type_args.deinit(gpa);
        self.receiver_borrows.deinit(gpa);
        self.implicit_borrows.deinit(gpa);
        self.for_elements.deinit(gpa);
        self.guard_refs.deinit(gpa);
        self.mut_reborrow_exprs.deinit(gpa);
        self.method_targets.deinit(gpa);
        self.closure_captures.deinit(gpa);
        self.coercions.deinit(gpa);
        self.fns.deinit(gpa);
        self.statics.deinit(gpa);
        self.trait_impls.deinit(gpa);
        self.def_to_typedef.deinit(gpa);
        self.def_to_fn.deinit(gpa);
        self.def_to_static.deinit(gpa);
        self.arena.deinit();
    }

    pub fn callArgs(self: *const TypedModule, eid: ExprId) []const MonoTypeId {
        return if (self.call_type_args.get(eid)) |call| call.args else &.{};
    }
    pub fn getFn(self: *const TypedModule, id: FnId) *const TypedFnInfo {
        return &self.fns.items[id.index()];
    }
    pub fn getStatic(self: *const TypedModule, id: StaticId) *const TypedStaticInfo {
        return &self.statics.items[id.index()];
    }
};
