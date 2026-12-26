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

pub const Attribute = struct {
    name: SymbolId,
    arg: ?SymbolId = null,
    args: []const ExprId = &.{},
    span: Span,
};

pub const TypeBound = struct {
    uses: ?[]const SymbolId = null,
    relaxed: bool = false, // `?Discard`, `?Escape`
    path: []const SymbolId,
    args: []const TypeExprId = &.{},
    /// For callable trait bounds: Fn(A, B) -> R
    fn_params: ?[]const TypeExprId = null,
    fn_ret: ?TypeExprId = null,
    span: Span,
};

pub const GenericParam = struct {
    name: SymbolId,
    is_const: bool = false,
    const_ty: ?TypeExprId = null,
    bounds: []const TypeBound = &.{},
    span: Span,
};

pub const OriginExpr = struct {
    fields: []const SymbolId = &.{},
    is_deref: bool, // `*self` vs `v`
    name: SymbolId,
    span: Span,
};

pub const FnParam = struct {
    is_mut: bool = false,
    name: SymbolId,
    ty: TypeExprId,
    span: Span,
};

pub const FnDecl = struct {
    is_suspend: bool = false,
    is_pub: bool = false,
    is_unsafe: bool = false,
    is_extern: bool = false,
    extern_abi: ?SymbolId = null,
    attrs: []const Attribute = &.{},
    name: SymbolId,
    generic_params: []const GenericParam = &.{},
    params: []const FnParam = &.{},
    ret_type: ?TypeExprId = null,
    from_clause: ?[]const OriginExpr = null,
    uses_clause: ?[]const SymbolId = null,
    body: ?ExprId = null,
    span: Span,
};

pub const StructField = struct {
    is_pub: bool = false,
    name: SymbolId,
    ty: TypeExprId,
    span: Span,
};

pub const StructDecl = struct {
    is_pub: bool = false,
    attrs: []const Attribute = &.{},
    is_copy: bool = false,
    is_view: bool = false,
    is_linear: bool = false,
    is_pinned: bool = false,
    is_extern: bool = false,
    packed_backing: ?TypeExprId = null,
    name: SymbolId,
    generic_params: []const GenericParam = &.{},
    fields: []const StructField = &.{},
    span: Span,
};

pub const EnumVariant = struct {
    name: SymbolId,
    payload_types: []const TypeExprId = &.{},
    named_fields: []const StructField = &.{},
    span: Span,
};

pub const EnumDecl = struct {
    is_pub: bool = false,
    attrs: []const Attribute = &.{},
    name: SymbolId,
    generic_params: []const GenericParam = &.{},
    variants: []const EnumVariant = &.{},
    span: Span,
};

pub const AssocTypeDecl = struct {
    name: SymbolId,
    bounds: []const TypeBound = &.{},
    default_ty: ?TypeExprId = null,
    span: Span,
};

pub const TraitDecl = struct {
    is_pub: bool = false,
    name: SymbolId,
    generic_params: []const GenericParam = &.{},
    assoc_types: []const AssocTypeDecl = &.{},
    methods: []const FnDecl = &.{},
    span: Span,
};

pub const AssocTypeBinding = struct {
    name: SymbolId,
    ty: TypeExprId,
    span: Span,
};

pub const ImplDecl = struct {
    generic_params: []const GenericParam = &.{},
    trait_ref: ?TypeExprId = null,
    target_type: TypeExprId,
    assoc_types: []const AssocTypeBinding = &.{},
    methods: []const FnDecl = &.{},
    span: Span,
};

pub const StaticDecl = struct {
    is_pub: bool = false,
    is_mut: bool = false,
    is_late: bool = false,
    name: SymbolId,
    ty: TypeExprId,
    init: ?ExprId = null,
    span: Span,
};

pub const TypeAliasDecl = struct {
    is_pub: bool = false,
    name: SymbolId,
    generic_params: []const GenericParam = &.{},
    target: TypeExprId,
    span: Span,
};

pub const Item = struct {
    span: Span,
    kind: union(enum) {
        use_decl: []const SymbolId,
        fn_decl: FnDecl,
        struct_decl: StructDecl,
        enum_decl: EnumDecl,
        trait_decl: TraitDecl,
        impl_decl: ImplDecl,
        static_decl: StaticDecl,
        type_alias: TypeAliasDecl,
    },
};

pub const RefKind = enum { shared, exclusive, out };

pub const TypeExpr = struct {
    is_suspend: bool = false,
    span: Span,
    kind: union(enum) {
        quantified: struct { params: []const GenericParam, body: TypeExprId },
        erased_fn: []const TypeBound,
        unit,
        never,
        int_arg: u64,
        named: struct {
            path: []const SymbolId,
            args: []const TypeExprId,
        },
        ref_ty: struct {
            kind: RefKind,
            inner: TypeExprId,
        },
        raw_ptr: struct {
            is_mut: bool,
            inner: TypeExprId,
        },
        slice: TypeExprId,
        array: struct {
            elem: TypeExprId,
            len: ExprId,
        },
        tuple: []const TypeExprId,
        fn_ptr: struct {
            for_params: []const GenericParam,
            params: []const TypeExprId,
            ret: ?TypeExprId,
            from_clause: ?[]const OriginExpr,
            uses_clause: ?[]const SymbolId,
        },
        impl_trait: struct {
            for_params: []const GenericParam,
            bounds: []const TypeBound,
        },
        dyn_trait: struct {
            for_params: []const GenericParam,
            bounds: []const TypeBound,
        },
    },
};

pub const UnaryOp = enum {
    neg,
    not,
    deref,
    ref_shared,
    ref_mut,
    ref_out,
};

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

pub const MatchArm = struct {
    pattern: PatternId,
    guard: ?ExprId = null,
    body: ExprId,
    span: Span,
};

pub const StructFieldInit = struct {
    name: SymbolId,
    value: ExprId,
    span: Span,
};

pub const ClosureParam = struct {
    pattern: ?PatternId = null,
    name: SymbolId,
    ty: ?TypeExprId = null,
    span: Span,
};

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
        char_lit: u8,
        unit_lit,
        path: []const SymbolId,
        unary: struct {
            op: UnaryOp,
            operand: ExprId,
        },
        binary: struct {
            op: BinaryOp,
            lhs: ExprId,
            rhs: ExprId,
        },
        try_op: ExprId,
        field: struct {
            base: ExprId,
            name: SymbolId,
        },
        index: struct {
            base: ExprId,
            idx: ExprId,
        },
        call: struct {
            callee: ExprId,
            args: []const ExprId,
        },
        method_call: struct {
            receiver: ExprId,
            method: SymbolId,
            args: []const ExprId,
        },
        struct_lit: struct {
            path: []const SymbolId,
            fields: []const StructFieldInit,
        },
        tuple_lit: []const ExprId,
        array_lit: []const ExprId,
        block: struct {
            stmts: []const StmtId,
            tail: ?ExprId,
        },
        unsafe_block: ExprId,
        if_expr: struct {
            cond: ExprId,
            then_branch: ExprId,
            else_branch: ?ExprId,
        },
        match_expr: struct {
            scrutinee: ExprId,
            arms: []const MatchArm,
        },
        wait_expr: ExprId,
        join_expr: ExprId,
        scope_expr: struct { parallel: bool, body: ExprId },
        race_expr: []const ExprId,
        all_expr: []const ExprId,
        spawn_expr: struct { allocator: ?ExprId, path: []const SymbolId, types: []const TypeExprId, args: []const ExprId },
        while_expr: struct {
            cond: ExprId,
            body: ExprId,
        },
        loop_expr: ExprId,
        for_expr: struct {
            pattern: PatternId,
            iter: ExprId,
            body: ExprId,
        },
        closure: struct {
            is_move: bool,
            params: []const ClosureParam,
            ret_type: ?TypeExprId,
            body: ExprId,
        },
        return_expr: ?ExprId,
        break_expr: ?ExprId,
        continue_expr,
        become_expr: ExprId,
        ascribe: struct {
            expr: ExprId,
            ty: TypeExprId,
        },
    },
};

pub const Stmt = struct {
    span: Span,
    kind: union(enum) {
        let_stmt: struct {
            pattern: PatternId,
            ty: ?TypeExprId,
            init: ?ExprId,
        },
        on_cancel: ExprId,
        defer_stmt: ExprId,
        errdefer_stmt: ExprId,
        expr_stmt: struct {
            expr: ExprId,
            has_semi: bool,
        },
        item_stmt: ItemId,
    },
};

pub const PatternField = struct {
    name: SymbolId,
    pattern: ?PatternId = null, // null means shorthand `{ saved }`
    span: Span,
};

pub const Pattern = struct {
    span: Span,
    kind: union(enum) {
        wildcard,
        alternatives: []const PatternId,
        literal: ExprId,
        borrow: struct { name: SymbolId, exclusive: bool },
        ident: struct {
            is_mut: bool,
            name: SymbolId,
        },
        int_lit: u64,
        bool_lit: bool,
        path: []const SymbolId,
        tuple: []const PatternId,
        variant_tuple: struct {
            path: []const SymbolId,
            elems: []const PatternId,
        },
        struct_pat: struct {
            path: []const SymbolId,
            fields: []const PatternField,
            has_rest: bool,
        },
    },
};

/// Immutable parsed AST produced by Layer 1a (`mutual_syntax`).
pub const Ast = struct {
    items: std.ArrayList(Item) = .empty,
    top_level_items: std.ArrayList(ItemId) = .empty,
    exprs: std.ArrayList(Expr) = .empty,
    stmts: std.ArrayList(Stmt) = .empty,
    types: std.ArrayList(TypeExpr) = .empty,
    patterns: std.ArrayList(Pattern) = .empty,
    arena: std.heap.ArenaAllocator,

    pub fn init(gpa: std.mem.Allocator) Ast {
        return .{
            .arena = std.heap.ArenaAllocator.init(gpa),
        };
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
        if (items.len == 0) return &.{};
        return try self.arena.allocator().dupe(T, items);
    }

    pub fn addItem(self: *Ast, gpa: std.mem.Allocator, item: Item) !ItemId {
        const id: ItemId = @fromBackingInt(@intCast(@as(u32, @intCast(self.items.items.len))));
        try self.items.append(gpa, item);
        return id;
    }

    pub fn addExpr(self: *Ast, gpa: std.mem.Allocator, expr: Expr) !ExprId {
        const id: ExprId = @fromBackingInt(@intCast(@as(u32, @intCast(self.exprs.items.len))));
        try self.exprs.append(gpa, expr);
        return id;
    }

    pub fn addStmt(self: *Ast, gpa: std.mem.Allocator, stmt: Stmt) !StmtId {
        const id: StmtId = @fromBackingInt(@intCast(@as(u32, @intCast(self.stmts.items.len))));
        try self.stmts.append(gpa, stmt);
        return id;
    }

    pub fn addType(self: *Ast, gpa: std.mem.Allocator, ty: TypeExpr) !TypeExprId {
        const id: TypeExprId = @fromBackingInt(@intCast(@as(u32, @intCast(self.types.items.len))));
        try self.types.append(gpa, ty);
        return id;
    }

    pub fn addPattern(self: *Ast, gpa: std.mem.Allocator, pat: Pattern) !PatternId {
        const id: PatternId = @fromBackingInt(@intCast(@as(u32, @intCast(self.patterns.items.len))));
        try self.patterns.append(gpa, pat);
        return id;
    }
};
