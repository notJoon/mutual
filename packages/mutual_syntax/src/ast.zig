const std = @import("std");
const base = @import("mutual_base");
const Span = base.Span;
const SymbolId = base.SymbolId;

pub const ItemId = enum(u32) {
    none = std.math.maxInt(u32),
    _,
    pub fn index(self: ItemId) usize {
        return @backingInt(self);
    }
};
pub const ExprId = enum(u32) {
    none = std.math.maxInt(u32),
    _,
    pub fn index(self: ExprId) usize {
        return @backingInt(self);
    }
};
pub const StmtId = enum(u32) {
    none = std.math.maxInt(u32),
    _,
    pub fn index(self: StmtId) usize {
        return @backingInt(self);
    }
};
pub const TypeExprId = enum(u32) {
    none = std.math.maxInt(u32),
    _,
    pub fn index(self: TypeExprId) usize {
        return @backingInt(self);
    }
};
pub const PatternId = enum(u32) {
    none = std.math.maxInt(u32),
    _,
    pub fn index(self: PatternId) usize {
        return @backingInt(self);
    }
};

pub const Attribute = struct { name: SymbolId, arg: ?SymbolId = null, span: Span };
pub const TypeBound = struct { relaxed: bool = false, path: []const SymbolId, args: []const TypeExprId = &.{}, fn_params: ?[]const TypeExprId = null, fn_ret: ?TypeExprId = null, span: Span };
pub const GenericParam = struct { name: SymbolId, bounds: []const TypeBound = &.{}, span: Span };
pub const OriginExpr = struct { fields: []const SymbolId = &.{}, is_deref: bool, is_disjoint: bool = false, name: SymbolId, span: Span };
pub const FnParam = struct { is_mut: bool = false, name: SymbolId, ty: TypeExprId, span: Span };

pub const FnDecl = struct {
    is_pub: bool = false,
    is_extern: bool = false,
    attrs: []const Attribute = &.{},
    name: SymbolId,
    generic_params: []const GenericParam = &.{},
    params: []const FnParam = &.{},
    ret_type: ?TypeExprId = null,
    from_clause: ?[]const OriginExpr = null,
    body: ?ExprId = null,
    span: Span,
};

pub const StructField = struct { is_pub: bool = false, name: SymbolId, ty: TypeExprId, span: Span };
pub const StructDecl = struct {
    is_pub: bool = false,
    attrs: []const Attribute = &.{},
    is_copy: bool = false,
    is_view: bool = false,
    is_linear: bool = false,
    is_pinned: bool = false,
    is_extern: bool = false,
    name: SymbolId,
    generic_params: []const GenericParam = &.{},
    fields: []const StructField = &.{},
    span: Span,
};

pub const EnumVariant = struct { name: SymbolId, payload_types: []const TypeExprId = &.{}, named_fields: []const StructField = &.{}, span: Span };
pub const EnumDecl = struct {
    is_pub: bool = false,
    attrs: []const Attribute = &.{},
    is_copy: bool = false,
    is_view: bool = false,
    is_linear: bool = false,
    is_pinned: bool = false,
    name: SymbolId,
    generic_params: []const GenericParam = &.{},
    variants: []const EnumVariant = &.{},
    span: Span,
};

pub const AssocTypeDecl = struct { name: SymbolId, bounds: []const TypeBound = &.{}, default_ty: ?TypeExprId = null, span: Span };
pub const TraitDecl = struct { is_pub: bool = false, name: SymbolId, generic_params: []const GenericParam = &.{}, assoc_types: []const AssocTypeDecl = &.{}, methods: []const FnDecl = &.{}, span: Span };
pub const AssocTypeBinding = struct { name: SymbolId, ty: TypeExprId, span: Span };
pub const ImplDecl = struct { generic_params: []const GenericParam = &.{}, trait_ref: ?TypeExprId = null, target_type: TypeExprId, assoc_types: []const AssocTypeBinding = &.{}, methods: []const FnDecl = &.{}, span: Span };
pub const StaticDecl = struct { is_pub: bool = false, name: SymbolId, ty: TypeExprId, init: ?ExprId = null, span: Span };
pub const TypeAliasDecl = struct { is_pub: bool = false, name: SymbolId, generic_params: []const GenericParam = &.{}, target: TypeExprId, span: Span };

pub const Item = struct {
    span: Span,
    kind: union(enum) { use_decl: []const SymbolId, fn_decl: FnDecl, struct_decl: StructDecl, enum_decl: EnumDecl, trait_decl: TraitDecl, impl_decl: ImplDecl, static_decl: StaticDecl, type_alias: TypeAliasDecl },
};

pub const RefKind = enum { shared, exclusive, out };
pub const TypeExpr = struct {
    span: Span,
    kind: union(enum) {
        erased_fn: []const TypeBound,
        unit,
        never,
        int_arg: u64,
        named: struct { path: []const SymbolId, args: []const TypeExprId },
        ref_ty: struct { kind: RefKind, inner: TypeExprId },
        raw_ptr: struct { is_mut: bool, inner: TypeExprId },
        slice: TypeExprId,
        array: struct { elem: TypeExprId, len: ExprId },
        tuple: []const TypeExprId,
        fn_ptr: struct { params: []const TypeExprId, ret: ?TypeExprId },
        impl_trait: struct { bounds: []const TypeBound },
        dyn_trait: struct { bounds: []const TypeBound },
    },
};

pub const UnaryOp = enum { neg, not, deref, ref_shared, ref_mut, ref_out };
pub const BinaryOp = enum {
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
    log_and,
    log_or,
    bit_and,
    bit_or,
    bit_xor,
    shl,
    shr,
    assign,
    add_assign,
    sub_assign,
    mul_assign,
    div_assign,
    rem_assign,
};

pub const MatchArm = struct { pattern: PatternId, guard: ?ExprId = null, body: ExprId, span: Span };
pub const StructFieldInit = struct { name: SymbolId, value: ExprId, span: Span };
pub const ClosureParam = struct { pattern: PatternId, ty: ?TypeExprId = null };

pub const Expr = struct {
    argument_label: ?SymbolId = null,
    span: Span,
    kind: union(enum) {
        float_lit: f64,
        multi_index: struct { base: ExprId, args: []const ExprId },
        range_expr: struct { start: ExprId, end: ExprId },
        int_lit: u64,
        bool_lit: bool,
        string_lit: SymbolId,
        char_lit: u21,
        unit_lit,
        path: []const SymbolId,
        unary: struct { op: UnaryOp, operand: ExprId },
        binary: struct { op: BinaryOp, lhs: ExprId, rhs: ExprId },
        try_op: ExprId,
        field: struct { base: ExprId, name: SymbolId },
        index: struct { base: ExprId, idx: ExprId },
        call: struct { callee: ExprId, type_args: []const TypeExprId = &.{}, args: []const ExprId },
        method_call: struct { receiver: ExprId, method: SymbolId, type_args: []const TypeExprId = &.{}, args: []const ExprId },
        struct_lit: struct { path: []const SymbolId, type_args: []const TypeExprId = &.{}, fields: []const StructFieldInit },
        tuple_lit: []const ExprId,
        array_lit: []const ExprId,
        /// `[x; N]`: `x` evaluated once and copied into each of the `N` elements.
        array_repeat: struct { elem: ExprId, len: ExprId },
        block: struct { stmts: []const StmtId, tail: ?ExprId },
        unsafe_block: ExprId,
        if_expr: struct { cond: ExprId, then_branch: ExprId, else_branch: ?ExprId },
        match_expr: struct { scrutinee: ExprId, arms: []const MatchArm },
        while_expr: struct { cond: ExprId, body: ExprId },
        loop_expr: ExprId,
        for_expr: struct { pattern: PatternId, iter: ExprId, body: ExprId },
        closure: struct { is_move: bool, params: []const ClosureParam, ret_type: ?TypeExprId, body: ExprId },
        return_expr: ?ExprId,
        break_expr: ?ExprId,
        continue_expr,
        become_expr: ExprId,
        ascribe: struct { expr: ExprId, ty: TypeExprId },
    },
};

pub const Stmt = struct {
    span: Span,
    kind: union(enum) {
        let_stmt: struct { pattern: PatternId, ty: ?TypeExprId, init: ?ExprId },
        expr_stmt: struct { expr: ExprId, has_semi: bool },
        item_stmt: ItemId,
    },
};

pub const PatternField = struct { name: SymbolId, pattern: ?PatternId = null, span: Span };
pub const Pattern = struct {
    span: Span,
    kind: union(enum) {
        wildcard,
        alternatives: []const PatternId,
        literal: ExprId,
        borrow: struct { name: SymbolId, exclusive: bool },
        ident: struct { is_mut: bool, name: SymbolId },
        int_lit: u64,
        bool_lit: bool,
        path: []const SymbolId,
        tuple: []const PatternId,
        variant_tuple: struct { path: []const SymbolId, elems: []const PatternId },
        struct_pat: struct { path: []const SymbolId, fields: []const PatternField },
    },
};

pub const Ast = struct {
    items: std.ArrayList(Item) = .empty,
    top_level_items: std.ArrayList(ItemId) = .empty,
    exprs: std.ArrayList(Expr) = .empty,
    stmts: std.ArrayList(Stmt) = .empty,
    types: std.ArrayList(TypeExpr) = .empty,
    patterns: std.ArrayList(Pattern) = .empty,
    arena: std.heap.ArenaAllocator,

    pub fn init(gpa: std.mem.Allocator) Ast {
        return .{ .arena = std.heap.ArenaAllocator.init(gpa) };
    }
    pub fn deinit(self: *Ast, gpa: std.mem.Allocator) void {
        self.items.deinit(gpa);
        self.top_level_items.deinit(gpa);
        self.exprs.deinit(gpa);
        self.stmts.deinit(gpa);
        self.types.deinit(gpa);
        self.patterns.deinit(gpa);
        self.arena.deinit();
    }
    pub fn dupe(self: *Ast, comptime T: type, items: []const T) ![]const T {
        return if (items.len == 0) &.{} else try self.arena.allocator().dupe(T, items);
    }
    fn push(comptime Id: type, list: anytype, gpa: std.mem.Allocator, val: anytype) !Id {
        const id: Id = @fromBackingInt(@intCast(@as(u32, @intCast(list.items.len))));
        try list.append(gpa, val);
        return id;
    }
    pub fn addItem(self: *Ast, gpa: std.mem.Allocator, v: Item) !ItemId {
        return push(ItemId, &self.items, gpa, v);
    }
    pub fn negativeInt(self: *const Ast, id: ExprId) ?u64 {
        const k = self.exprs.items[id.index()].kind;
        if (k != .unary or k.unary.op != .neg) return null;
        const operand = self.exprs.items[k.unary.operand.index()].kind;
        return if (operand == .int_lit) operand.int_lit else null;
    }

    pub fn addExpr(self: *Ast, gpa: std.mem.Allocator, v: Expr) !ExprId {
        return push(ExprId, &self.exprs, gpa, v);
    }
    pub fn addStmt(self: *Ast, gpa: std.mem.Allocator, v: Stmt) !StmtId {
        return push(StmtId, &self.stmts, gpa, v);
    }
    pub fn addType(self: *Ast, gpa: std.mem.Allocator, v: TypeExpr) !TypeExprId {
        return push(TypeExprId, &self.types, gpa, v);
    }
    pub fn addPattern(self: *Ast, gpa: std.mem.Allocator, v: Pattern) !PatternId {
        return push(PatternId, &self.patterns, gpa, v);
    }
};
