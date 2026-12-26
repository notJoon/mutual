const std = @import("std");
const base = @import("mutual_base");
const syntax = @import("mutual_syntax");
const types = @import("mutual_types");
const resolve = @import("mutual_resolve");
const sema = @import("mutual_sema");
const ir = @import("ir.zig");

const Span = base.Span;
const SymbolId = base.SymbolId;
const Interner = base.Interner;
const Csr = base.Csr;
const Ast = syntax.Ast;
const ast_mod = syntax.ast;
const ResolvedModule = resolve.ResolvedModule;
const TypedModule = sema.TypedModule;
const MonoTypeId = types.MonoTypeId;
const FnId = types.FnId;
const StaticId = types.StaticId;

/// Stage 4: Lower `TypedModule` (TIR) into RPO-ordered CSR `NirModule`.
/// Expands `?`, explicit drops, scope ends, two-phase borrows, implicit shared borrows,
/// SSA view origin variables, and constructs module call graph CSR.
pub fn lowerToNir(
    gpa: std.mem.Allocator,
    ast: *const Ast,
    resolved: *const ResolvedModule,
    typed: *const TypedModule,
    interner: *const Interner,
) !ir.NirModule {
    var mod = ir.NirModule.init(gpa);
    errdefer mod.deinit(gpa);
    mod.type_arena = &typed.type_arena;

    var traits = typed.def_to_trait.iterator();
    while (traits.next()) |entry| try mod.trait_names.put(gpa, entry.value_ptr.*, resolved.getDef(entry.key_ptr.*).name);

    // Lower statics
    for (typed.statics.items) |st| {
        var init_val: ir.ConstVal = .{ .int = 0 };
        if (st.init) |ie| {
            switch (ast.exprs.items[ie.index()].kind) {
                .int_lit => |v| init_val = .{ .int = v },
                .bool_lit => |b| init_val = .{ .bool_val = b },
                else => {},
            }
        }
        try mod.statics.append(gpa, .{
            .id = st.id,
            .name = st.name,
            .ty = st.ty,
            .is_pub = st.is_pub,
            .init_val = init_val,
            .span = st.span,
        });
    }

    var call_edges: std.ArrayList(Csr(u32).Edge) = .empty;
    defer call_edges.deinit(gpa);

    // Lower each function
    for (typed.fns.items) |fn_info| {
        const nir_fn = try lowerFn(gpa, ast, resolved, typed, interner, &mod, fn_info, &call_edges);
        try mod.fns.append(gpa, nir_fn);
    }

    mod.call_graph_csr = try Csr(u32).buildFromEdges(gpa, mod.fns.items.len, call_edges.items);
    return mod;
}

const RawBlock = struct {
    stmts: std.ArrayList(ir.Stmt) = .empty,
    terminator: ?ir.Terminator = null,

    fn deinit(self: *RawBlock, gpa: std.mem.Allocator) void {
        self.stmts.deinit(gpa);
    }
};

const ScopeFrame = struct {
    locals: std.ArrayList(ir.NirLocalId) = .empty,

    fn deinit(self: *ScopeFrame, gpa: std.mem.Allocator) void {
        self.locals.deinit(gpa);
    }
};

const FnLowerer = struct {
    gpa: std.mem.Allocator,
    ast: *const Ast,
    resolved: *const ResolvedModule,
    typed: *const TypedModule,
    interner: *const Interner,
    mod: *ir.NirModule,
    fn_info: sema.TypedFnInfo,
    call_edges: *std.ArrayList(Csr(u32).Edge),

    locals: std.ArrayList(ir.NirLocal) = .empty,
    field_paths: std.ArrayList(ir.Place) = .empty,
    resolve_to_nir: std.AutoHashMapUnmanaged(resolve.LocalId, ir.NirLocalId) = .empty,
    blocks: std.ArrayList(RawBlock) = .empty,
    cur_block: u32 = 0,
    scopes: std.ArrayList(ScopeFrame) = .empty,
    next_origin: u32 = 0,
    return_local: ir.NirLocalId = .none,
    loop_stack: std.ArrayList(struct { break_bb: u32, cont_bb: u32, scope_depth: usize }) = .empty,

    fn deinit(self: *FnLowerer) void {
        self.locals.deinit(self.gpa);
        self.field_paths.deinit(self.gpa);
        self.resolve_to_nir.deinit(self.gpa);
        for (self.blocks.items) |*b| b.deinit(self.gpa);
        self.blocks.deinit(self.gpa);
        for (self.scopes.items) |*s| s.deinit(self.gpa);
        self.scopes.deinit(self.gpa);
        self.loop_stack.deinit(self.gpa);
    }

    fn allocOrigin(self: *FnLowerer) ir.OriginVarId {
        const id: ir.OriginVarId = @fromBackingInt(@intCast(self.next_origin));
        self.next_origin += 1;
        return id;
    }

    fn newBlock(self: *FnLowerer) !u32 {
        const id: u32 = @intCast(self.blocks.items.len);
        try self.blocks.append(self.gpa, .{});
        return id;
    }

    fn addLocal(self: *FnLowerer, name: SymbolId, ty: MonoTypeId, is_param: bool, param_index: u16, is_mut: bool, span: Span) !ir.NirLocalId {
        const id: ir.NirLocalId = @fromBackingInt(@intCast(@as(u32, @intCast(self.locals.items.len))));
        const props = self.typed.type_arena.propsOf(ty);
        const is_view = props.isViewKind();
        const origin_var = if (is_view) self.allocOrigin() else ir.OriginVarId.none;
        const mono = self.typed.type_arena.getMono(ty);
        const content_origin = if (mono == .ref_ty and self.typed.type_arena.isViewKind(mono.ref_ty.inner))
            self.allocOrigin()
        else
            ir.OriginVarId.none;
        var comp_origins: []const ir.OriginVarId = &.{};
        if (mono == .tuple and is_view) {
            const arr = try self.mod.arena.allocator().alloc(ir.OriginVarId, mono.tuple.len);
            for (mono.tuple, arr) |elem_ty, *ov| {
                ov.* = if (self.typed.type_arena.isViewKind(elem_ty)) self.allocOrigin() else .none;
            }
            comp_origins = arr;
        }
        var has_drop = false;
        switch (mono) {
            .named => |n| has_drop = self.typed.type_arena.getTypeDef(n.def).has_drop,
            else => {},
        }
        try self.locals.append(self.gpa, .{
            .id = id,
            .name = name,
            .ty = ty,
            .usage = props.usageGrade(),
            .is_view = is_view,
            .is_param = is_param,
            .param_index = param_index,
            .pass_mode = self.typed.type_arena.passModeOf(ty),
            .is_mut = is_mut,
            .has_drop = has_drop,
            .origin_var = origin_var,
            .component_origins = comp_origins,
            .content_origin_var = content_origin,
            .span = span,
        });
        return id;
    }

    fn allocTemp(self: *FnLowerer, ty: MonoTypeId, span: Span) !ir.NirLocalId {
        const id = try self.addLocal(.empty, ty, false, 0, true, span);
        // Track linear temporaries in the active scope so discarded/unbound linear values cannot leak!
        if (self.locals.items[id.index()].usage == .linear and self.scopes.items.len > 0) {
            try self.scopes.items[self.scopes.items.len - 1].locals.append(self.gpa, id);
        }
        return id;
    }

    fn allocReturnTemp(self: *FnLowerer, ty: MonoTypeId, span: Span) !ir.NirLocalId {
        return try self.addLocal(.empty, ty, false, 0, true, span);
    }

    fn emit(self: *FnLowerer, input: ir.Stmt) !void {
        var stmt = input;
        if (@import("builtin").mode != .debug and stmt.kind == .assign and stmt.kind.assign.rvalue == .binary) {
            const op = &stmt.kind.assign.rvalue.binary.op;
            op.* = switch (op.*) {
                .add => .add_wrap,
                .sub => .sub_wrap,
                .mul => .mul_wrap,
                else => op.*,
            };
        }
        if (self.blocks.items[self.cur_block].terminator != null) return;
        try self.blocks.items[self.cur_block].stmts.append(self.gpa, stmt);
    }

    fn terminate(self: *FnLowerer, term: ir.Terminator) void {
        if (self.blocks.items[self.cur_block].terminator != null) return;
        self.blocks.items[self.cur_block].terminator = term;
    }

    fn pushScope(self: *FnLowerer) !void {
        try self.scopes.append(self.gpa, .{});
    }

    fn emitScopeExit(self: *FnLowerer, frame_idx: usize, span: Span) anyerror!void {
        // Emit explicit drops and scope_end for locals in LIFO order
        var li = self.scopes.items[frame_idx].locals.items.len;
        while (li > 0) {
            li -= 1;
            const lid = self.scopes.items[frame_idx].locals.items[li];
            const l = self.locals.items[lid.index()];
            if (l.usage == .affine) {
                try self.emit(.{ .span = span, .kind = .{ .drop = .{ .local = lid } } });
            }
            try self.emit(.{ .span = span, .kind = .{ .scope_end = lid } });
        }
    }

    fn emitScopesDownTo(self: *FnLowerer, target_depth: usize, span: Span) anyerror!void {
        var i = self.scopes.items.len;
        while (i > target_depth) {
            i -= 1;
            try self.emitScopeExit(i, span);
        }
    }

    fn emitParamExits(self: *FnLowerer, span: Span) anyerror!void {
        var pi = self.fn_info.param_locals.len;
        while (pi > 0) {
            pi -= 1;
            const lid: ir.NirLocalId = @fromBackingInt(@intCast(@as(u32, @intCast(pi))));
            const l = self.locals.items[lid.index()];
            if (l.pass_mode != .owned) continue;
            if (l.usage == .affine) {
                try self.emit(.{ .span = span, .kind = .{ .drop = .{ .local = lid } } });
            }
            try self.emit(.{ .span = span, .kind = .{ .scope_end = lid } });
        }
    }

    fn emitAllScopesExit(self: *FnLowerer, span: Span) anyerror!void {
        try self.emitScopesDownTo(0, span);
        try self.emitParamExits(span);
    }

    fn popScope(self: *FnLowerer, span: Span) anyerror!void {
        const idx = self.scopes.items.len - 1;
        try self.emitScopeExit(idx, span);
        var frame = self.scopes.pop().?;
        frame.deinit(self.gpa);
    }

    fn dupPlace(self: *FnLowerer, root: ir.PlaceRoot, projs: []const ir.Projection) !ir.Place {
        const dup = if (projs.len == 0) &[_]ir.Projection{} else try self.mod.arena.allocator().dupe(ir.Projection, projs);
        return .{ .root = root, .projs = dup };
    }

    fn lowerPlace(self: *FnLowerer, eid: ast_mod.ExprId) anyerror!?ir.Place {
        const expr = self.ast.exprs.items[eid.index()];
        switch (expr.kind) {
            .path => {
                const res = self.resolved.expr_res[eid.index()];
                switch (res) {
                    .local => |lid| {
                        if (self.resolve_to_nir.get(lid)) |nlid| return ir.Place.local(nlid);
                    },
                    .def => |did| {
                        if (self.typed.def_to_static.get(did)) |sid| return ir.Place.staticVar(sid);
                        if (self.typed.def_to_fn.get(did)) |fid| try self.mod.fn_values.put(self.mod.arena.allocator(), fid, {});
                    },
                    else => {},
                }
                return null;
            },
            .field => |f| {
                const base_p = (try self.lowerPlace(f.base)) orelse return null;
                var list: std.ArrayList(ir.Projection) = .empty;
                defer list.deinit(self.gpa);
                try list.appendSlice(self.gpa, base_p.projs);
                // Resolve field index by name
                const base_ty = self.typed.expr_types[f.base.index()];
                if (self.typed.type_arena.getMono(base_ty) == .ref_ty) try list.append(self.gpa, .deref);
                const fidx = self.findFieldIndex(base_ty, f.name);
                try list.append(self.gpa, .{ .field = fidx });
                // When a record is split, track every sibling so that rebuilding the whole record is decidable.
                var container = self.typed.type_arena.getMono(base_ty);
                if (container == .ref_ty) container = self.typed.type_arena.getMono(container.ref_ty.inner);
                if (container == .named) {
                    const fields = self.typed.type_arena.getTypeDef(container.named.def).fields;
                    for (0..fields.len) |i| {
                        list.items[list.items.len - 1] = .{ .field = @intCast(i) };
                        const candidate = ir.Place{ .root = base_p.root, .projs = list.items };
                        for (self.field_paths.items) |known| {
                            if (known.eql(candidate)) break;
                        } else {
                            try self.field_paths.append(self.gpa, try self.dupPlace(candidate.root, candidate.projs));
                        }
                    }
                }
                list.items[list.items.len - 1] = .{ .field = fidx };
                return try self.dupPlace(base_p.root, list.items);
            },
            .index => |ix| {
                _ = try self.lowerExpr(ix.idx); // evaluate index expression (may have effects/reads)
                const base_p = (try self.lowerPlace(ix.base)) orelse return null;
                var list: std.ArrayList(ir.Projection) = .empty;
                defer list.deinit(self.gpa);
                try list.appendSlice(self.gpa, base_p.projs);
                if (self.typed.type_arena.getMono(self.typed.expr_types[ix.base.index()]) == .ref_ty) try list.append(self.gpa, .deref);
                try list.append(self.gpa, .index); // fold all indices to `[*]`
                return try self.dupPlace(base_p.root, list.items);
            },
            .unary => |u| {
                if (u.op == .deref) {
                    const base_p = (try self.lowerPlace(u.operand)) orelse blk: {
                        const value = try self.lowerExpr(u.operand);
                        break :blk switch (value) {
                            .copy, .move => |p| p,
                            else => return null,
                        };
                    };
                    var list: std.ArrayList(ir.Projection) = .empty;
                    defer list.deinit(self.gpa);
                    try list.appendSlice(self.gpa, base_p.projs);
                    try list.append(self.gpa, .deref);
                    return try self.dupPlace(base_p.root, list.items);
                }
                return null;
            },
            else => return null,
        }
    }

    fn findFieldIndex(self: *const FnLowerer, base_ty: MonoTypeId, fname: SymbolId) u16 {
        var cur = base_ty;
        for (0..4) |_| {
            switch (self.typed.type_arena.getMono(cur)) {
                .ref_ty => |r| cur = r.inner,
                .named => |n| {
                    const td = self.typed.type_arena.getTypeDef(n.def);
                    if (td.builtin == .mmio_ty and n.args.len >= 1) {
                        cur = n.args[0];
                        continue;
                    }
                    for (td.fields, 0..) |fd, i| {
                        if (fd.name == fname) return @intCast(i);
                    }
                    return 0;
                },
                else => return 0,
            }
        }
        return 0;
    }

    fn operandForPlace(self: *const FnLowerer, p: ir.Place, ty: MonoTypeId) ir.Operand {
        if (self.typed.type_arena.isCopy(ty)) return .{ .copy = p };
        return .{ .move = p };
    }

    fn snapshotScalar(self: *FnLowerer, eid: ast_mod.ExprId) anyerror!ir.Operand {
        const op = try self.lowerExpr(eid);
        if (op != .copy) return op;
        const ty = self.typed.expr_types[eid.index()];
        switch (self.typed.type_arena.getMono(ty)) {
            .int_ty, .bool_ty => {},
            else => return op,
        }
        const tmp = try self.allocTemp(ty, self.ast.exprs.items[eid.index()].span);
        try self.emit(.{ .span = self.ast.exprs.items[eid.index()].span, .kind = .{ .assign = .{ .dest = ir.Place.local(tmp), .rvalue = .{ .use = op } } } });
        return .{ .copy = ir.Place.local(tmp) };
    }

    fn lowerBorrow(self: *FnLowerer, place: ir.Place, ty: MonoTypeId, kind: ir.BorrowKind, span: Span) !ir.Operand {
        const dest = try self.allocTemp(ty, span);
        const local = &self.locals.items[dest.index()];
        if (kind == .out) local.out_target = place;
        var value: ir.Rvalue = .{ .borrow = .{ .kind = kind, .place = place } };
        if (place.root == .local and place.projs.len > 0 and place.projs[0] == .deref) {
            const src = self.locals.items[place.root.local.index()];
            if (src.is_view) {
                value = .{ .reborrow = .{ .kind = kind, .source_view = src.id, .place = place } };
            }
        }
        try self.emit(.{ .span = span, .kind = .{ .assign = .{
            .dest = ir.Place.local(dest),
            .rvalue = value,
            .ssa_origin = local.origin_var,
        } } });
        return self.operandForPlace(ir.Place.local(dest), ty);
    }

    fn lowerExpr(self: *FnLowerer, eid: ast_mod.ExprId) anyerror!ir.Operand {
        const expr = self.ast.exprs.items[eid.index()];
        if (self.typed.implicit_borrows.get(eid)) |ref_ty| {
            const orig_ty = self.typed.expr_types[eid.index()];
            const orig_mode = self.typed.type_arena.passModeOf(orig_ty);
            if (try self.lowerPlace(eid)) |p| {
                if (orig_mode == .mut_view) {
                    const projs = try self.mod.arena.allocator().alloc(ir.Projection, p.projs.len + 1);
                    @memcpy(projs[0..p.projs.len], p.projs);
                    projs[p.projs.len] = .deref;
                    return try self.lowerBorrow(.{ .root = p.root, .projs = projs }, ref_ty, .shared, expr.span);
                }
                return try self.lowerBorrow(p, ref_ty, .shared, expr.span);
            }
            const val = try self.lowerExprInner(eid);
            const tmp = try self.allocTemp(orig_ty, expr.span);
            if (self.scopes.items.len > 0 and self.locals.items[tmp.index()].usage != .linear) {
                try self.scopes.items[self.scopes.items.len - 1].locals.append(self.gpa, tmp);
            }
            try self.emit(.{
                .span = expr.span,
                .kind = .{ .assign = .{
                    .dest = ir.Place.local(tmp),
                    .rvalue = .{ .use = val },
                    .ssa_origin = self.locals.items[tmp.index()].origin_var,
                } },
            });
            if (orig_mode == .mut_view) {
                return try self.lowerBorrow(.{ .root = .{ .local = tmp }, .projs = &.{.deref} }, ref_ty, .shared, expr.span);
            }
            return try self.lowerBorrow(ir.Place.local(tmp), ref_ty, .shared, expr.span);
        }
        return try self.lowerExprInner(eid);
    }

    fn lowerExprInner(self: *FnLowerer, eid: ast_mod.ExprId) anyerror!ir.Operand {
        const expr = self.ast.exprs.items[eid.index()];
        const ty = self.typed.expr_types[eid.index()];
        switch (expr.kind) {
            .multi_index, .range_expr, .float_lit => return error.UnsupportedOperand,
            .int_lit => |v| return .{ .constant = .{ .int = v } },
            .bool_lit => |b| return .{ .constant = .{ .bool_val = b } },
            .char_lit => |c| return .{ .constant = .{ .char_val = c } },
            .string_lit => |s| return .{ .constant = .{ .str_val = s } },
            .unit_lit => return .{ .constant = .unit },
            .path => {
                if (try self.lowerPlace(eid)) |p| {
                    return self.operandForPlace(p, ty);
                }
                return .{ .constant = .unit };
            },
            .field, .index => {
                if (try self.lowerPlace(eid)) |p| {
                    return self.operandForPlace(p, ty);
                }
                return .{ .constant = .unit };
            },
            .unary => |u| {
                switch (u.op) {
                    .ref_shared, .ref_mut, .ref_out => {
                        const bkind: ir.BorrowKind = switch (u.op) {
                            .ref_shared => .shared,
                            .ref_mut => .exclusive,
                            .ref_out => .out,
                            else => unreachable,
                        };
                        var place = (try self.lowerPlace(u.operand)) orelse blk: {
                            const val = try self.lowerExpr(u.operand);
                            const tmp = try self.allocTemp(self.typed.expr_types[u.operand.index()], expr.span);
                            try self.emit(.{
                                .span = expr.span,
                                .kind = .{ .assign = .{ .dest = ir.Place.local(tmp), .rvalue = .{ .use = val } } },
                            });
                            break :blk ir.Place.local(tmp);
                        };
                        if (self.typed.mut_reborrow_exprs.contains(eid)) {
                            const projs = try self.mod.arena.allocator().alloc(ir.Projection, place.projs.len + 1);
                            @memcpy(projs[0..place.projs.len], place.projs);
                            projs[place.projs.len] = .deref;
                            place = .{ .root = place.root, .projs = projs };
                        }
                        if (place.projs.len == 0 and place.root == .local) {
                            const target_l = &self.locals.items[place.root.local.index()];
                            if (target_l.is_view) target_l.address_taken = true;
                        }
                        return self.lowerBorrow(place, ty, bkind, expr.span);
                    },
                    .deref => {
                        // Special case: dereferencing Box<T> in match `*t` -> emit box_unbox for cell reuse!
                        const op_ty = self.typed.expr_types[u.operand.index()];
                        if (self.typed.type_arena.getMono(op_ty) == .named) {
                            const n = self.typed.type_arena.getMono(op_ty).named;
                            if (self.typed.type_arena.getTypeDef(n.def).builtin == .box_ty) {
                                if (try self.lowerPlace(u.operand)) |p| {
                                    if (p.root == .local and p.projs.len == 0) {
                                        const dest = try self.allocTemp(ty, expr.span);
                                        try self.emit(.{
                                            .span = expr.span,
                                            .kind = .{ .box_unbox = .{ .src = p.root.local, .dest = dest, .type_def = n.def } },
                                        });
                                        return self.operandForPlace(ir.Place.local(dest), ty);
                                    }
                                }
                            }
                        }
                        if (try self.lowerPlace(eid)) |p| {
                            return self.operandForPlace(p, ty);
                        }
                        return .{ .constant = .unit };
                    },
                    .neg, .not => {
                        const operand = self.ast.exprs.items[u.operand.index()].kind;
                        const mt = self.typed.type_arena.getMono(ty);
                        if (u.op == .neg and operand == .int_lit and mt == .int_ty and mt.int_ty.signed) {
                            const mask = @as(u64, std.math.maxInt(u64)) >> @as(u6, @intCast(64 - mt.int_ty.bits));
                            return .{ .constant = .{ .int = (0 -% operand.int_lit) & mask } };
                        }
                        const val = try self.lowerExpr(u.operand);
                        const dest = try self.allocTemp(ty, expr.span);
                        try self.emit(.{
                            .span = expr.span,
                            .kind = .{ .assign = .{
                                .dest = ir.Place.local(dest),
                                .rvalue = if (u.op == .neg) .{ .binary = .{ .operand_ty = ty, .op = .sub, .lhs = .{ .constant = .{ .int = 0 } }, .rhs = val } } else .{ .unary = .{ .operand_ty = ty, .op = .not, .operand = val } },
                            } },
                        });
                        return .{ .copy = ir.Place.local(dest) };
                    },
                }
            },
            .binary => |b| {
                if (b.op == .assign or b.op == .add_assign or b.op == .sub_assign or b.op == .mul_assign or b.op == .div_assign or b.op == .rem_assign) {
                    const rhs = try self.lowerExpr(b.rhs);
                    const lhs_place = (try self.lowerPlace(b.lhs)) orelse return .{ .constant = .unit };
                    if (b.op == .assign) {
                        // SSA origin allocation for non-address-taken view local reassignment
                        var ssa_o = ir.OriginVarId.none;
                        if (lhs_place.projs.len == 0 and lhs_place.root == .local) {
                            const l = &self.locals.items[lhs_place.root.local.index()];
                            if (l.is_view) {
                                ssa_o = if (l.address_taken) l.origin_var else self.allocOrigin();
                            }
                        }
                        try self.emit(.{
                            .span = expr.span,
                            .kind = .{ .assign = .{ .dest = lhs_place, .rvalue = .{ .use = rhs }, .ssa_origin = ssa_o } },
                        });
                    } else {
                        const bin_op: ir.BinOp = switch (b.op) {
                            .add_assign => .add,
                            .sub_assign => .sub,
                            .mul_assign => .mul,
                            .div_assign => .div,
                            .rem_assign => .rem,
                            else => unreachable,
                        };
                        try self.emit(.{
                            .span = expr.span,
                            .kind = .{ .assign = .{
                                .dest = lhs_place,
                                .rvalue = .{ .binary = .{ .operand_ty = self.typed.expr_types[b.lhs.index()], .op = bin_op, .lhs = .{ .copy = lhs_place }, .rhs = rhs } },
                            } },
                        });
                    }
                    return .{ .constant = .unit };
                }

                if (b.op == .log_and or b.op == .log_or) {
                    const lhs = try self.lowerExpr(b.lhs);
                    const dest = try self.allocTemp(.bool_ty, expr.span);
                    const rhs_bb = try self.newBlock();
                    const join_bb = try self.newBlock();
                    const is_or = b.op == .log_or;
                    try self.emit(.{ .span = expr.span, .kind = .{ .assign = .{ .dest = ir.Place.local(dest), .rvalue = .{ .use = .{ .constant = .{ .bool_val = is_or } } } } } });
                    self.terminate(.{ .span = expr.span, .kind = .{ .branch = .{ .cond = lhs, .then_bb = @fromBackingInt(@intCast(if (is_or) join_bb else rhs_bb)), .else_bb = @fromBackingInt(@intCast(if (is_or) rhs_bb else join_bb)) } } });
                    self.cur_block = rhs_bb;
                    const rhs = try self.lowerExpr(b.rhs);
                    try self.emit(.{ .span = expr.span, .kind = .{ .assign = .{ .dest = ir.Place.local(dest), .rvalue = .{ .use = rhs } } } });
                    self.terminate(.{ .span = expr.span, .kind = .{ .goto = @fromBackingInt(@intCast(join_bb)) } });
                    self.cur_block = join_bb;
                    return .{ .copy = ir.Place.local(dest) };
                }
                var lhs = try self.snapshotScalar(b.lhs);
                var rhs = try self.lowerExpr(b.rhs);
                // Comparison operators (`Ord`/`Eq`) borrow/read operands rather than moving non-Copy values!
                switch (b.op) {
                    .eq, .ne, .lt, .le, .gt, .ge => {
                        if (lhs == .move) {
                            const p = lhs.move;
                            lhs = .{ .copy = p };
                        }
                        if (rhs == .move) {
                            const p = rhs.move;
                            rhs = .{ .copy = p };
                        }
                    },
                    else => {},
                }
                const dest = try self.allocTemp(ty, expr.span);
                const op: ir.BinOp = switch (b.op) {
                    .add => .add,
                    .add_wrap => .add_wrap,
                    .add_sat => .add_sat,
                    .sub => .sub,
                    .sub_wrap => .sub_wrap,
                    .sub_sat => .sub_sat,
                    .mul => .mul,
                    .mul_wrap => .mul_wrap,
                    .div => .div,
                    .rem => .rem,
                    .eq => .eq,
                    .ne => .ne,
                    .lt => .lt,
                    .le => .le,
                    .gt => .gt,
                    .ge => .ge,
                    .log_and, .bit_and => .bit_and,
                    .log_or, .bit_or => .bit_or,
                    .bit_xor => .bit_xor,
                    .shl => .shl,
                    .shr => .shr,
                    else => .add,
                };
                try self.emit(.{
                    .span = expr.span,
                    .kind = .{ .assign = .{
                        .dest = ir.Place.local(dest),
                        .rvalue = .{ .binary = .{ .operand_ty = self.typed.expr_types[b.lhs.index()], .op = op, .lhs = lhs, .rhs = rhs } },
                    } },
                });
                return .{ .copy = ir.Place.local(dest) };
            },
            .try_op => |inner| {
                // Lower `e?` into explicit branch + scope cleanup + early return
                const val = try self.lowerExpr(inner);
                const ok_bb = try self.newBlock();
                const err_bb = try self.newBlock();
                self.terminate(.{
                    .span = expr.span,
                    .kind = .{ .branch = .{ .cond = val, .then_bb = @fromBackingInt(@intCast(ok_bb)), .else_bb = @fromBackingInt(@intCast(err_bb)) } },
                });
                self.cur_block = err_bb;
                try self.emitAllScopesExit(expr.span);
                self.terminate(.{ .span = expr.span, .kind = .{ .return_val = val } });
                // Ok path continues
                self.cur_block = ok_bb;
                const dest = try self.allocTemp(ty, expr.span);
                try self.emit(.{
                    .span = expr.span,
                    .kind = .{ .assign = .{ .dest = ir.Place.local(dest), .rvalue = .{ .use = val } } },
                });
                return self.operandForPlace(ir.Place.local(dest), ty);
            },
            .call => |c| {
                const res = self.resolved.expr_res[c.callee.index()];
                if (res == .builtin and res.builtin == .box_new_fn) {
                    const inner = if (c.args.len > 0) try self.lowerExpr(c.args[0]) else ir.Operand{ .constant = .unit };
                    const dest = try self.allocTemp(ty, expr.span);
                    try self.emit(.{
                        .span = expr.span,
                        .kind = .{ .assign = .{ .dest = ir.Place.local(dest), .rvalue = .{ .box_new = .{ .inner = inner } } } },
                    });
                    return .{ .move = ir.Place.local(dest) };
                }
                if (res == .builtin and res.builtin == .unbox_fn and c.args.len == 1) {
                    if (try self.lowerPlace(c.args[0])) |p| {
                        if (p.root == .local and p.projs.len == 0) {
                            const dest = try self.allocTemp(ty, expr.span);
                            try self.emit(.{
                                .span = expr.span,
                                .kind = .{ .box_unbox = .{ .src = p.root.local, .dest = dest } },
                            });
                            return self.operandForPlace(ir.Place.local(dest), ty);
                        }
                    }
                    const inner = try self.lowerExpr(c.args[0]);
                    const tmp = try self.allocTemp(self.typed.expr_types[c.args[0].index()], expr.span);
                    try self.emit(.{ .span = expr.span, .kind = .{ .assign = .{ .dest = ir.Place.local(tmp), .rvalue = .{ .use = inner } } } });
                    const dest = try self.allocTemp(ty, expr.span);
                    try self.emit(.{ .span = expr.span, .kind = .{ .box_unbox = .{ .src = tmp, .dest = dest } } });
                    return self.operandForPlace(ir.Place.local(dest), ty);
                }
                if (res == .builtin and res.builtin == .panic_fn) {
                    for (c.args) |a| _ = try self.lowerExpr(a);
                    try self.emit(.{
                        .span = expr.span,
                        .kind = .{ .call = .{ .callee = .{ .intrinsic = .panic_abort }, .args = &.{}, .dest = ir.Place.local(try self.allocTemp(.unit, expr.span)) } },
                    });
                    self.terminate(.{ .span = expr.span, .kind = .abort });
                    return .{ .constant = .unit };
                }
                var callee: ir.CallCallee = .{ .intrinsic = .panic_abort };
                switch (res) {
                    .def => |did| {
                        if (self.typed.def_to_fn.get(did)) |fid| {
                            callee = .{ .direct = fid };
                            try self.call_edges.append(self.gpa, .{ .from = @backingInt(self.fn_info.id), .to = @backingInt(fid) });
                        } else {
                            // Struct / Variant constructor
                            var fields = try self.gpa.alloc(ir.Operand, c.args.len);
                            defer self.gpa.free(fields);
                            for (c.args, 0..) |a, i| fields[i] = try self.lowerExpr(a);
                            const dest = try self.allocTemp(ty, expr.span);
                            const dinfo = self.resolved.getDef(did);
                            try self.emit(.{
                                .span = expr.span,
                                .kind = .{ .assign = .{
                                    .dest = ir.Place.local(dest),
                                    .rvalue = .{ .aggregate = .{
                                        .variant_index = @intCast(dinfo.sub_index),
                                        .fields = try self.mod.arena.allocator().dupe(ir.Operand, fields),
                                        .is_view_struct = self.typed.type_arena.isViewKind(ty),
                                    } },
                                    .ssa_origin = self.locals.items[dest.index()].origin_var,
                                } },
                            });
                            return self.operandForPlace(ir.Place.local(dest), ty);
                        }
                    },
                    .local => |lid| {
                        if (self.resolve_to_nir.get(lid)) |nlid| {
                            const nl = self.locals.items[nlid.index()];
                            callee = if (nl.is_param) .{ .indirect_param = nl.param_index } else .{ .indirect_local = nlid };
                        }
                    },
                    .builtin => |bk| {
                        callee = switch (bk) {
                            .panic_fn => .{ .intrinsic = .panic_abort },
                            else => .{ .intrinsic = .panic_abort },
                        };
                    },
                    else => {},
                }
                var arg_ops = try self.gpa.alloc(ir.Operand, c.args.len);
                defer self.gpa.free(arg_ops);
                for (c.args, 0..) |a, i| {
                    const arg = self.ast.exprs.items[a.index()];
                    const arg_ty = self.typed.expr_types[a.index()];
                    if (callee == .direct and arg.kind == .path and
                        self.typed.type_arena.passModeOf(arg_ty) == .mut_view and
                        self.typed.type_arena.passModeOf(self.typed.getFn(callee.direct).param_types[i]) == .mut_view)
                    {
                        if (try self.lowerPlace(a)) |p| {
                            arg_ops[i] = try self.lowerBorrow(.{ .root = p.root, .projs = &.{.deref} }, arg_ty, .exclusive, arg.span);
                            continue;
                        }
                    }
                    arg_ops[i] = try self.snapshotScalar(a);
                }
                const dest = try self.allocTemp(ty, expr.span);
                const dest_o = self.locals.items[dest.index()].origin_var;
                try self.emit(.{
                    .span = expr.span,
                    .kind = .{ .call = .{
                        .callee = callee,
                        .type_args = self.typed.call_type_args.get(eid) orelse &.{},
                        .args = try self.mod.arena.allocator().dupe(ir.Operand, arg_ops),
                        .dest = ir.Place.local(dest),
                        .dest_origin = dest_o,
                    } },
                });
                // A non-escaping result and Escape pointees cannot carry the argument loan past the call.
                if (callee == .direct and self.typed.type_arena.propsOf(ty).escape) {
                    const params = self.typed.getFn(callee.direct).param_types;
                    for (params) |param| {
                        const pt = self.typed.type_arena.getMono(param);
                        if (pt == .ref_ty and !self.typed.type_arena.propsOf(pt.ref_ty.inner).escape) break;
                    } else for (c.args, arg_ops) |arg, op| {
                        const arg_kind = self.ast.exprs.items[arg.index()].kind;
                        if (arg_kind != .unary) continue;
                        switch (arg_kind.unary.op) {
                            .ref_shared, .ref_mut, .ref_out => {},
                            else => continue,
                        }
                        const place = switch (op) {
                            .copy, .move => |place| place,
                            else => continue,
                        };
                        if (place.root == .local and place.projs.len == 0)
                            try self.emit(.{ .span = expr.span, .kind = .{ .scope_end = place.root.local } });
                    }
                }
                return self.operandForPlace(ir.Place.local(dest), ty);
            },
            .method_call => |mc| {
                const mname = self.interner.resolve(mc.method);
                var recv_place = try self.lowerPlace(mc.receiver);
                if (recv_place != null and (std.mem.eql(u8, mname, "read") or std.mem.eql(u8, mname, "write")) and self.typed.type_arena.getMono(self.typed.expr_types[mc.receiver.index()]) == .ref_ty) {
                    const place = recv_place.?;
                    const projs = try self.mod.arena.allocator().alloc(ir.Projection, place.projs.len + 1);
                    @memcpy(projs[0..place.projs.len], place.projs);
                    projs[place.projs.len] = .deref;
                    recv_place = .{ .root = place.root, .projs = projs };
                }
                if (std.mem.eql(u8, mname, "len")) {
                    const p = recv_place orelse return .{ .constant = .{ .int = 0 } };
                    const dest = try self.allocTemp(.usize_ty, expr.span);
                    try self.emit(.{
                        .span = expr.span,
                        .kind = .{ .assign = .{ .dest = ir.Place.local(dest), .rvalue = .{ .len_of = p } } },
                    });
                    return .{ .copy = ir.Place.local(dest) };
                }
                if (std.mem.eql(u8, mname, "read")) {
                    const p = recv_place orelse return .{ .constant = .{ .int = 0 } };
                    const dest = try self.allocTemp(ty, expr.span);
                    try self.emit(.{
                        .span = expr.span,
                        .kind = .{ .assign = .{ .dest = ir.Place.local(dest), .rvalue = .{ .mmio_read = p } } },
                    });
                    return .{ .copy = ir.Place.local(dest) };
                }
                // Two-phase borrow for `&mut` receiver (`v.push(v.len())`, `d.body.normalize()`, `u.write_byte(b)`):
                var reserved_borrow: ?ir.NirLocalId = null;
                var arg_list: std.ArrayList(ir.Operand) = .empty;
                defer arg_list.deinit(self.gpa);

                const resolved_target = self.typed.method_targets.get(eid);
                const target_needs_mut = if (resolved_target) |fid| blk: {
                    const f = self.typed.getFn(fid);
                    break :blk f.param_types.len > 0 and self.typed.type_arena.passModeOf(f.param_types[0]) == .mut_view;
                } else false;
                const target_needs_shared = if (resolved_target) |fid| blk: {
                    const f = self.typed.getFn(fid);
                    break :blk f.param_types.len > 0 and self.typed.type_arena.passModeOf(f.param_types[0]) == .shared_view;
                } else false;

                if (recv_place) |rp| {
                    const rty = self.typed.expr_types[mc.receiver.index()];
                    const rmode = self.typed.type_arena.passModeOf(rty);
                    if (std.mem.eql(u8, mname, "push") or std.mem.eql(u8, mname, "write") or target_needs_mut) {
                        const mut_ref_ty = self.typed.receiver_borrows.get(eid) orelse rty;
                        if (rmode == .mut_view and target_needs_mut and rp.projs.len == 0) {
                            const reborrow_place = try self.dupPlace(rp.root, &.{.deref});
                            try arg_list.append(self.gpa, try self.lowerBorrow(reborrow_place, rty, .exclusive, expr.span));
                        } else {
                            const btmp = try self.allocTemp(mut_ref_ty, expr.span);
                            self.locals.items[btmp.index()].is_view = true;
                            if (self.locals.items[btmp.index()].origin_var == .none) {
                                self.locals.items[btmp.index()].origin_var = self.allocOrigin();
                            }
                            try self.emit(.{
                                .span = expr.span,
                                .kind = .{ .assign = .{
                                    .dest = ir.Place.local(btmp),
                                    .rvalue = .{ .borrow = .{ .kind = .exclusive, .place = rp, .two_phase = true } },
                                    .ssa_origin = self.locals.items[btmp.index()].origin_var,
                                } },
                            });
                            reserved_borrow = btmp;
                            try arg_list.append(self.gpa, .{ .move = ir.Place.local(btmp) });
                        }
                    } else if (target_needs_shared and rmode != .shared_view) {
                        const sh_ty = self.typed.receiver_borrows.get(eid) orelse rty;
                        const target_place = if (rmode == .mut_view) try self.dupPlace(rp.root, &.{.deref}) else rp;
                        try arg_list.append(self.gpa, try self.lowerBorrow(target_place, sh_ty, .shared, expr.span));
                    } else {
                        try arg_list.append(self.gpa, try self.lowerExpr(mc.receiver));
                    }
                } else {
                    try arg_list.append(self.gpa, try self.lowerExpr(mc.receiver));
                }

                // Step 2: Evaluate arguments (while two-phase borrow is only reserved, NOT active!)
                for (mc.args) |a| try arg_list.append(self.gpa, try self.lowerExpr(a));

                // Step 3: Activate two-phase borrow right before call!
                if (reserved_borrow) |btmp| {
                    try self.emit(.{ .span = expr.span, .kind = .{ .activate_two_phase = btmp } });
                }

                const callee: ir.CallCallee = if (std.mem.eql(u8, mname, "push"))
                    .{ .intrinsic = .vec_push }
                else if (std.mem.eql(u8, mname, "write"))
                    .{ .intrinsic = .mmio_write }
                else if (resolved_target) |fid| blk: {
                    try self.call_edges.append(self.gpa, .{ .from = @backingInt(self.fn_info.id), .to = @backingInt(fid) });
                    break :blk .{ .direct = fid };
                } else blk: {
                    for (self.typed.fns.items) |fi| {
                        if (fi.is_method and fi.name == mc.method) {
                            try self.call_edges.append(self.gpa, .{ .from = @backingInt(self.fn_info.id), .to = @backingInt(fi.id) });
                            break :blk .{ .direct = fi.id };
                        }
                    }
                    break :blk .{ .intrinsic = .vec_push };
                };

                const dest = try self.allocTemp(ty, expr.span);
                const dest_o = self.locals.items[dest.index()].origin_var;
                try self.emit(.{
                    .span = expr.span,
                    .kind = .{ .call = .{
                        .callee = callee,
                        .type_args = self.typed.call_type_args.get(eid) orelse &.{},
                        .args = try self.mod.arena.allocator().dupe(ir.Operand, arg_list.items),
                        .dest = ir.Place.local(dest),
                        .dest_origin = dest_o,
                    } },
                });
                if (reserved_borrow) |btmp| {
                    if (self.typed.type_arena.propsOf(ty).escape) {
                        try self.emit(.{ .span = expr.span, .kind = .{ .scope_end = btmp } });
                    }
                }
                return self.operandForPlace(ir.Place.local(dest), ty);
            },
            .struct_lit => |sl| {
                var fields = try self.gpa.alloc(ir.Operand, sl.fields.len);
                defer self.gpa.free(fields);
                for (sl.fields) |f| fields[self.findFieldIndex(ty, f.name)] = try self.snapshotScalar(f.value);
                const dest = try self.allocTemp(ty, expr.span);
                const is_view = self.typed.type_arena.isViewKind(ty);
                const td_id: types.TypeDefId = switch (self.typed.type_arena.getMono(ty)) {
                    .named => |n| n.def,
                    else => .none,
                };
                try self.emit(.{
                    .span = expr.span,
                    .kind = .{ .assign = .{
                        .dest = ir.Place.local(dest),
                        .rvalue = .{ .aggregate = .{
                            .type_def = td_id,
                            .fields = try self.mod.arena.allocator().dupe(ir.Operand, fields),
                            .is_view_struct = is_view,
                        } },
                        .ssa_origin = self.locals.items[dest.index()].origin_var,
                    } },
                });
                return self.operandForPlace(ir.Place.local(dest), ty);
            },
            .tuple_lit => |elems| {
                var ops = try self.gpa.alloc(ir.Operand, elems.len);
                defer self.gpa.free(ops);
                for (elems, 0..) |e, i| ops[i] = try self.lowerExpr(e);
                const dest = try self.allocTemp(ty, expr.span);
                try self.emit(.{
                    .span = expr.span,
                    .kind = .{ .assign = .{
                        .dest = ir.Place.local(dest),
                        .rvalue = .{ .aggregate = .{ .fields = try self.mod.arena.allocator().dupe(ir.Operand, ops) } },
                        .ssa_origin = self.locals.items[dest.index()].origin_var,
                    } },
                });
                return self.operandForPlace(ir.Place.local(dest), ty);
            },
            .array_lit => |elems| {
                var ops = try self.gpa.alloc(ir.Operand, elems.len);
                defer self.gpa.free(ops);
                for (elems, 0..) |e, i| ops[i] = try self.lowerExpr(e);
                const dest = try self.allocTemp(ty, expr.span);
                try self.emit(.{
                    .span = expr.span,
                    .kind = .{ .assign = .{
                        .dest = ir.Place.local(dest),
                        .rvalue = .{ .aggregate = .{ .fields = try self.mod.arena.allocator().dupe(ir.Operand, ops) } },
                    } },
                });
                return self.operandForPlace(ir.Place.local(dest), ty);
            },
            .block => |blk| {
                try self.pushScope();
                for (blk.stmts) |sid| {
                    const st = self.ast.stmts.items[sid.index()];
                    switch (st.kind) {
                        .let_stmt => |ls| {
                            const init_op: ?ir.Operand = if (ls.init) |ie| try self.lowerExpr(ie) else null;
                            try self.lowerPatternBind(ls.pattern, init_op, st.span);
                        },
                        .expr_stmt => |es| _ = try self.lowerExpr(es.expr),
                        .item_stmt => {},
                    }
                }
                const tail_op: ir.Operand = if (blk.tail) |t| try self.lowerExpr(t) else .{ .constant = .unit };
                // Preserve tail value in a temp OUTSIDE the popping scope so local scope_end doesn't kill return value prematurely unless it borrows a local!
                const res_tmp = try self.allocReturnTemp(ty, expr.span);
                try self.emit(.{
                    .span = expr.span,
                    .kind = .{ .assign = .{
                        .dest = ir.Place.local(res_tmp),
                        .rvalue = .{ .use = tail_op },
                        .ssa_origin = self.locals.items[res_tmp.index()].origin_var,
                    } },
                });
                try self.popScope(expr.span);
                if (self.locals.items[res_tmp.index()].usage == .linear and self.scopes.items.len > 0) {
                    try self.scopes.items[self.scopes.items.len - 1].locals.append(self.gpa, res_tmp);
                }
                return self.operandForPlace(ir.Place.local(res_tmp), ty);
            },
            .unsafe_block => |blk| return try self.lowerExpr(blk),
            .if_expr => |ife| {
                const cond = try self.lowerExpr(ife.cond);
                const then_bb = try self.newBlock();
                const else_bb = try self.newBlock();
                const join_bb = try self.newBlock();
                const dest = try self.allocTemp(ty, expr.span);

                self.terminate(.{
                    .span = expr.span,
                    .kind = .{ .branch = .{ .cond = cond, .then_bb = @fromBackingInt(@intCast(then_bb)), .else_bb = @fromBackingInt(@intCast(else_bb)) } },
                });

                self.cur_block = then_bb;
                const tval = try self.lowerExpr(ife.then_branch);
                try self.emit(.{
                    .span = expr.span,
                    .kind = .{ .assign = .{ .dest = ir.Place.local(dest), .rvalue = .{ .use = tval }, .ssa_origin = self.locals.items[dest.index()].origin_var } },
                });
                self.terminate(.{ .span = expr.span, .kind = .{ .goto = @fromBackingInt(@intCast(join_bb)) } });

                self.cur_block = else_bb;
                const eval = if (ife.else_branch) |eb| try self.lowerExpr(eb) else ir.Operand{ .constant = .unit };
                try self.emit(.{
                    .span = expr.span,
                    .kind = .{ .assign = .{ .dest = ir.Place.local(dest), .rvalue = .{ .use = eval }, .ssa_origin = self.locals.items[dest.index()].origin_var } },
                });
                self.terminate(.{ .span = expr.span, .kind = .{ .goto = @fromBackingInt(@intCast(join_bb)) } });

                self.cur_block = join_bb;
                return self.operandForPlace(ir.Place.local(dest), ty);
            },
            .match_expr => |me| {
                const scr = try self.snapshotScalar(me.scrutinee);
                const join_bb = try self.newBlock();
                const dest = try self.allocTemp(ty, expr.span);
                const arena = self.mod.arena.allocator();
                const discr_ty = self.typed.expr_types[me.scrutinee.index()];
                const discr = if (scr == .move) ir.Operand{ .copy = scr.move } else scr;
                for (me.arms, 0..) |arm, arm_index| {
                    const next = try self.newBlock();
                    const res = self.resolved.pat_res[arm.pattern.index()];
                    const value: ?u64 = switch (self.ast.patterns.items[arm.pattern.index()].kind) {
                        .int_lit => |n| n,
                        .bool_lit => |v| @intFromBool(v),
                        else => if (res == .def and self.resolved.getDef(res.def).kind == .variant_def) self.resolved.getDef(res.def).sub_index else null,
                    };
                    if (arm_index + 1 < me.arms.len or arm.guard != null) if (value) |v| {
                        const matched = try self.newBlock();
                        self.terminate(.{ .span = arm.span, .kind = .{ .switch_int = .{
                            .discr = discr,
                            .discr_ty = discr_ty,
                            .values = try arena.dupe(u64, &.{v}),
                            .targets = try arena.dupe(ir.BlockId, &.{@fromBackingInt(@intCast(matched))}),
                            .otherwise = @fromBackingInt(@intCast(next)),
                        } } });
                        self.cur_block = matched;
                    };
                    try self.pushScope();
                    try self.lowerPatternBind(arm.pattern, scr, arm.span);
                    if (arm.guard) |guard| {
                        const cond = try self.lowerExpr(guard);
                        const body = try self.newBlock();
                        const failed = try self.newBlock();
                        self.terminate(.{ .span = arm.span, .kind = .{ .branch = .{ .cond = cond, .then_bb = @fromBackingInt(@intCast(body)), .else_bb = @fromBackingInt(@intCast(failed)) } } });
                        self.cur_block = failed;
                        try self.emitScopeExit(self.scopes.items.len - 1, arm.span);
                        self.terminate(.{ .span = arm.span, .kind = .{ .goto = @fromBackingInt(@intCast(next)) } });
                        self.cur_block = body;
                    }
                    const aval = try self.lowerExpr(arm.body);
                    try self.emit(.{
                        .span = arm.span,
                        .kind = .{ .assign = .{ .dest = ir.Place.local(dest), .rvalue = .{ .use = aval }, .ssa_origin = self.locals.items[dest.index()].origin_var } },
                    });
                    try self.popScope(arm.span);
                    self.terminate(.{ .span = arm.span, .kind = .{ .goto = @fromBackingInt(@intCast(join_bb)) } });
                    self.cur_block = next;
                }
                self.terminate(.{ .span = expr.span, .kind = .abort });
                self.cur_block = join_bb;
                return self.operandForPlace(ir.Place.local(dest), ty);
            },
            .while_expr => |we| {
                const head_bb = try self.newBlock();
                const body_bb = try self.newBlock();
                const exit_bb = try self.newBlock();
                self.terminate(.{ .span = expr.span, .kind = .{ .goto = @fromBackingInt(@intCast(head_bb)) } });

                self.cur_block = head_bb;
                const cond = try self.lowerExpr(we.cond);
                self.terminate(.{
                    .span = expr.span,
                    .kind = .{ .branch = .{ .cond = cond, .then_bb = @fromBackingInt(@intCast(body_bb)), .else_bb = @fromBackingInt(@intCast(exit_bb)) } },
                });

                try self.loop_stack.append(self.gpa, .{ .break_bb = exit_bb, .cont_bb = head_bb, .scope_depth = self.scopes.items.len });
                self.cur_block = body_bb;
                _ = try self.lowerExpr(we.body);
                self.terminate(.{ .span = expr.span, .kind = .{ .goto = @fromBackingInt(@intCast(head_bb)) } });
                _ = self.loop_stack.pop();

                self.cur_block = exit_bb;
                return .{ .constant = .unit };
            },
            .loop_expr => |body| {
                const body_bb = try self.newBlock();
                const exit_bb = try self.newBlock();
                self.terminate(.{ .span = expr.span, .kind = .{ .goto = @fromBackingInt(@intCast(body_bb)) } });
                try self.loop_stack.append(self.gpa, .{ .break_bb = exit_bb, .cont_bb = body_bb, .scope_depth = self.scopes.items.len });
                self.cur_block = body_bb;
                _ = try self.lowerExpr(body);
                self.terminate(.{ .span = expr.span, .kind = .{ .goto = @fromBackingInt(@intCast(body_bb)) } });
                _ = self.loop_stack.pop();
                self.cur_block = exit_bb;
                return .{ .constant = .unit };
            },
            .for_expr => |fe| {
                const iter_op = try self.lowerExpr(fe.iter);
                const head_bb = try self.newBlock();
                const body_bb = try self.newBlock();
                const exit_bb = try self.newBlock();
                self.terminate(.{ .span = expr.span, .kind = .{ .goto = @fromBackingInt(@intCast(head_bb)) } });
                self.cur_block = head_bb;
                self.terminate(.{
                    .span = expr.span,
                    .kind = .{ .branch = .{ .cond = iter_op, .then_bb = @fromBackingInt(@intCast(body_bb)), .else_bb = @fromBackingInt(@intCast(exit_bb)) } },
                });
                try self.loop_stack.append(self.gpa, .{ .break_bb = exit_bb, .cont_bb = head_bb, .scope_depth = self.scopes.items.len });
                self.cur_block = body_bb;
                try self.pushScope();
                try self.lowerPatternBind(fe.pattern, iter_op, expr.span);
                _ = try self.lowerExpr(fe.body);
                try self.popScope(expr.span);
                self.terminate(.{ .span = expr.span, .kind = .{ .goto = @fromBackingInt(@intCast(head_bb)) } });
                _ = self.loop_stack.pop();
                self.cur_block = exit_bb;
                return .{ .constant = .unit };
            },
            .closure => |cl| {
                var caps: std.ArrayList(ir.Operand) = .empty;
                defer caps.deinit(self.gpa);
                if (self.typed.expr_closure.get(eid)) |cid| {
                    if (self.typed.closure_captures.get(cid)) |entries| {
                        for (entries) |ce| {
                            if (self.resolve_to_nir.get(ce.local)) |nlid| {
                                if (!cl.is_move and ce.mutated) {
                                    const btmp = try self.allocTemp(ty, expr.span);
                                    self.locals.items[btmp.index()].is_view = true;
                                    if (self.locals.items[btmp.index()].origin_var == .none) {
                                        self.locals.items[btmp.index()].origin_var = self.allocOrigin();
                                    }
                                    try self.emit(.{
                                        .span = expr.span,
                                        .kind = .{ .assign = .{
                                            .dest = ir.Place.local(btmp),
                                            .rvalue = .{ .borrow = .{ .kind = .exclusive, .place = ir.Place.local(nlid) } },
                                            .ssa_origin = self.locals.items[btmp.index()].origin_var,
                                        } },
                                    });
                                    try caps.append(self.gpa, .{ .move = ir.Place.local(btmp) });
                                } else if (!cl.is_move and !ce.moved and !self.typed.type_arena.isCopy(ce.ty)) {
                                    const btmp = try self.allocTemp(ty, expr.span);
                                    self.locals.items[btmp.index()].is_view = true;
                                    if (self.locals.items[btmp.index()].origin_var == .none) {
                                        self.locals.items[btmp.index()].origin_var = self.allocOrigin();
                                    }
                                    try self.emit(.{
                                        .span = expr.span,
                                        .kind = .{ .assign = .{
                                            .dest = ir.Place.local(btmp),
                                            .rvalue = .{ .borrow = .{ .kind = .shared, .place = ir.Place.local(nlid) } },
                                            .ssa_origin = self.locals.items[btmp.index()].origin_var,
                                        } },
                                    });
                                    try caps.append(self.gpa, .{ .copy = ir.Place.local(btmp) });
                                } else {
                                    try caps.append(self.gpa, self.operandForPlace(ir.Place.local(nlid), ce.ty));
                                }
                            }
                        }
                    }
                }
                const dest = try self.allocTemp(ty, expr.span);
                try self.emit(.{
                    .span = expr.span,
                    .kind = .{ .assign = .{
                        .dest = ir.Place.local(dest),
                        .rvalue = .{ .aggregate = .{
                            .fields = try self.mod.arena.allocator().dupe(ir.Operand, caps.items),
                            .is_closure = true,
                        } },
                        .ssa_origin = self.locals.items[dest.index()].origin_var,
                    } },
                });
                return self.operandForPlace(ir.Place.local(dest), ty);
            },
            .return_expr => |rv| {
                const val = if (rv) |e| try self.lowerExpr(e) else ir.Operand{ .constant = .unit };
                const ret_tmp = try self.allocReturnTemp(self.fn_info.ret_type, expr.span);
                try self.emit(.{
                    .span = expr.span,
                    .kind = .{ .assign = .{
                        .dest = ir.Place.local(ret_tmp),
                        .rvalue = .{ .use = val },
                        .ssa_origin = self.locals.items[ret_tmp.index()].origin_var,
                    } },
                });
                try self.emitAllScopesExit(expr.span);
                self.terminate(.{ .span = expr.span, .kind = .{ .return_val = self.operandForPlace(ir.Place.local(ret_tmp), self.fn_info.ret_type) } });
                return .{ .constant = .unit };
            },
            .break_expr => |bv| {
                if (bv) |e| _ = try self.lowerExpr(e);
                if (self.loop_stack.items.len > 0) {
                    const top = self.loop_stack.items[self.loop_stack.items.len - 1];
                    try self.emitScopesDownTo(top.scope_depth, expr.span);
                    self.terminate(.{ .span = expr.span, .kind = .{ .goto = @fromBackingInt(@intCast(top.break_bb)) } });
                }
                return .{ .constant = .unit };
            },
            .continue_expr => {
                if (self.loop_stack.items.len > 0) {
                    const top = self.loop_stack.items[self.loop_stack.items.len - 1];
                    try self.emitScopesDownTo(top.scope_depth, expr.span);
                    self.terminate(.{ .span = expr.span, .kind = .{ .goto = @fromBackingInt(@intCast(top.cont_bb)) } });
                }
                return .{ .constant = .unit };
            },
            .become_expr => |be| {
                const inner_e = self.ast.exprs.items[be.index()];
                if (inner_e.kind == .call) {
                    const c = inner_e.kind.call;
                    var callee: ir.CallCallee = .{ .direct = self.fn_info.id };
                    if (self.resolved.expr_res[c.callee.index()] == .def) {
                        if (self.typed.def_to_fn.get(self.resolved.expr_res[c.callee.index()].def)) |fid| {
                            callee = .{ .direct = fid };
                            try self.call_edges.append(self.gpa, .{ .from = @backingInt(self.fn_info.id), .to = @backingInt(fid) });
                        }
                    }
                    var args = try self.gpa.alloc(ir.Operand, c.args.len);
                    defer self.gpa.free(args);
                    for (c.args, 0..) |a, i| {
                        const raw = try self.lowerExpr(a);
                        const is_view_param = switch (raw) {
                            .copy, .move => |p| p.root == .local and p.projs.len == 0 and self.locals.items[p.root.local.index()].is_param and self.locals.items[p.root.local.index()].pass_mode != .owned,
                            .constant => true,
                        };
                        if (is_view_param) {
                            args[i] = raw;
                        } else {
                            const aty = self.typed.expr_types[a.index()];
                            const atmp = try self.allocReturnTemp(aty, expr.span);
                            try self.emit(.{
                                .span = expr.span,
                                .kind = .{ .assign = .{
                                    .dest = ir.Place.local(atmp),
                                    .rvalue = .{ .use = raw },
                                    .ssa_origin = self.locals.items[atmp.index()].origin_var,
                                } },
                            });
                            args[i] = self.operandForPlace(ir.Place.local(atmp), aty);
                        }
                    }
                    try self.emitAllScopesExit(expr.span);
                    self.terminate(.{ .span = expr.span, .kind = .{ .tail_call = .{
                        .callee = callee,
                        .type_args = self.typed.call_type_args.get(be) orelse &.{},
                        .args = try self.mod.arena.allocator().dupe(ir.Operand, args),
                    } } });
                    return .{ .constant = .unit };
                }
                const v = try self.lowerExpr(be);
                const ret_tmp = try self.allocReturnTemp(self.fn_info.ret_type, expr.span);
                try self.emit(.{
                    .span = expr.span,
                    .kind = .{ .assign = .{
                        .dest = ir.Place.local(ret_tmp),
                        .rvalue = .{ .use = v },
                        .ssa_origin = self.locals.items[ret_tmp.index()].origin_var,
                    } },
                });
                try self.emitAllScopesExit(expr.span);
                self.terminate(.{ .span = expr.span, .kind = .{ .return_val = self.operandForPlace(ir.Place.local(ret_tmp), self.fn_info.ret_type) } });
                return .{ .constant = .unit };
            },
            .ascribe => |asc| return try self.lowerExpr(asc.expr),
        }
    }

    fn lowerPatternBind(self: *FnLowerer, pid: ast_mod.PatternId, init_op: ?ir.Operand, span: Span) anyerror!void {
        const pat = self.ast.patterns.items[pid.index()];
        switch (pat.kind) {
            .literal, .borrow, .alternatives => return error.UnsupportedPattern,
            .wildcard, .int_lit, .bool_lit => {},
            .ident => |id| {
                if (self.resolved.pat_res[pid.index()] == .local) {
                    const rlid = self.resolved.pat_res[pid.index()].local;
                    const lty = self.typed.local_types[rlid.index()];
                    const nlid = try self.addLocal(id.name, lty, false, 0, id.is_mut, pat.span);
                    try self.resolve_to_nir.put(self.gpa, rlid, nlid);
                    try self.scopes.items[self.scopes.items.len - 1].locals.append(self.gpa, nlid);
                    if (init_op) |op| {
                        try self.emit(.{
                            .span = span,
                            .kind = .{ .assign = .{
                                .dest = ir.Place.local(nlid),
                                .rvalue = .{ .use = op },
                                .ssa_origin = self.locals.items[nlid.index()].origin_var,
                            } },
                        });
                    }
                }
            },
            .tuple => |elems| {
                for (elems, 0..) |e, i| {
                    const elem_op: ?ir.Operand = if (init_op) |op| switch (op) {
                        .copy => |p| .{ .copy = try self.dupPlace(p.root, &.{.{ .field = @intCast(i) }}) },
                        .move => |p| .{ .move = try self.dupPlace(p.root, &.{.{ .field = @intCast(i) }}) },
                        .constant => op,
                    } else null;
                    try self.lowerPatternBind(e, elem_op, span);
                }
            },
            .variant_tuple => |vt| {
                var src_place: ?ir.Place = null;
                var src_ty: MonoTypeId = .unit;
                if (init_op) |op| {
                    src_ty = switch (op) {
                        .copy => |p| if (p.root == .local) self.locals.items[p.root.local.index()].ty else .unit,
                        .move => |p| if (p.root == .local) self.locals.items[p.root.local.index()].ty else .unit,
                        .constant => .unit,
                    };
                    const tmp = try self.allocReturnTemp(src_ty, span);
                    try self.emit(.{
                        .span = span,
                        .kind = .{ .assign = .{
                            .dest = ir.Place.local(tmp),
                            .rvalue = .{ .use = op },
                            .ssa_origin = self.locals.items[tmp.index()].origin_var,
                        } },
                    });
                    src_place = ir.Place.local(tmp);
                }
                for (vt.elems, 0..) |e, i| {
                    const elem_op: ?ir.Operand = if (src_place) |sp_place|
                        .{ .move = try self.dupPlace(sp_place.root, &.{.{ .field = @intCast(i) }}) }
                    else
                        null;
                    try self.lowerPatternBind(e, elem_op, span);
                }
            },
            .struct_pat => |sp| {
                // Destructure struct fields by projecting from a staging temp so both view origins
                // and runtime field values are preserved, while consuming the original struct!
                var src_place: ?ir.Place = null;
                var src_ty: MonoTypeId = .unit;
                if (init_op) |op| {
                    const op_ty: MonoTypeId = switch (op) {
                        .copy => |p| if (p.root == .local) self.locals.items[p.root.local.index()].ty else .unit,
                        .move => |p| if (p.root == .local) self.locals.items[p.root.local.index()].ty else .unit,
                        .constant => .unit,
                    };
                    src_ty = op_ty;
                    const tmp = try self.allocReturnTemp(op_ty, span);
                    try self.emit(.{
                        .span = span,
                        .kind = .{ .assign = .{
                            .dest = ir.Place.local(tmp),
                            .rvalue = .{ .use = op },
                            .ssa_origin = self.locals.items[tmp.index()].origin_var,
                        } },
                    });
                    src_place = ir.Place.local(tmp);
                }
                for (sp.fields) |f| {
                    const fidx = self.findFieldIndex(src_ty, f.name);
                    const field_op: ir.Operand = if (src_place) |sp_place|
                        .{ .copy = try self.dupPlace(sp_place.root, &.{.{ .field = fidx }}) }
                    else
                        .{ .constant = .{ .int = 0 } };
                    if (f.pattern) |sub| {
                        try self.lowerPatternBind(sub, field_op, span);
                    } else if (self.resolved.fn_locals.get(self.fn_info.def_id)) |locals| {
                        for (locals) |rlid| {
                            const li = self.resolved.getLocal(rlid);
                            if (li.name == f.name and li.span.start == f.span.start) {
                                const lty = self.typed.local_types[rlid.index()];
                                const nlid = try self.addLocal(f.name, lty, false, 0, false, f.span);
                                try self.resolve_to_nir.put(self.gpa, rlid, nlid);
                                try self.scopes.items[self.scopes.items.len - 1].locals.append(self.gpa, nlid);
                                try self.emit(.{
                                    .span = span,
                                    .kind = .{ .assign = .{
                                        .dest = ir.Place.local(nlid),
                                        .rvalue = .{ .use = field_op },
                                        .ssa_origin = self.locals.items[nlid.index()].origin_var,
                                    } },
                                });
                            }
                        }
                    }
                }
            },
            .path => {},
        }
    }
};

fn lowerFn(
    gpa: std.mem.Allocator,
    ast: *const Ast,
    resolved: *const ResolvedModule,
    typed: *const TypedModule,
    interner: *const Interner,
    mod: *ir.NirModule,
    fn_info: sema.TypedFnInfo,
    call_edges: *std.ArrayList(Csr(u32).Edge),
) !ir.NirFn {
    var out: ir.NirFn = .{
        .id = fn_info.id,
        .name = fn_info.name,
        .span = fn_info.span,
        .is_pub = fn_info.is_pub,
        .is_unsafe = fn_info.is_unsafe,
        .is_extern = fn_info.is_extern,
        .has_body = fn_info.body != null,
        .generic_param_count = @intCast(fn_info.generic_params.len),
        .param_count = @intCast(fn_info.param_types.len),
        .ret_type = fn_info.ret_type,
        .ret_is_view = typed.type_arena.isViewKind(fn_info.ret_type),
        .declared_bounds = fn_info.declared_bounds,
    };

    var lowerer = FnLowerer{
        .gpa = gpa,
        .ast = ast,
        .resolved = resolved,
        .typed = typed,
        .interner = interner,
        .mod = mod,
        .fn_info = fn_info,
        .call_edges = call_edges,
    };
    defer lowerer.deinit();

    // Register parameters as NIR locals 0..param_count
    for (fn_info.param_locals, 0..) |rlid, pi| {
        const li = resolved.getLocal(rlid);
        const pty = if (pi < fn_info.param_types.len) fn_info.param_types[pi] else MonoTypeId.unit;
        const nlid = try lowerer.addLocal(li.name, pty, true, @intCast(pi), li.is_mut, li.span);
        try lowerer.resolve_to_nir.put(gpa, rlid, nlid);
    }

    const body_eid = fn_info.body orelse {
        out.locals = try lowerer.locals.toOwnedSlice(gpa);
        out.origin_var_count = lowerer.next_origin;
        return out;
    };

    _ = try lowerer.newBlock(); // block 0 = entry
    try lowerer.pushScope();
    const res_op = try lowerer.lowerExpr(body_eid);

    // If entry/current block wasn't already terminated (e.g. by explicit return/abort/become), emit final return
    if (lowerer.blocks.items[lowerer.cur_block].terminator == null) {
        const ret_tmp = try lowerer.allocReturnTemp(fn_info.ret_type, fn_info.span);
        lowerer.return_local = ret_tmp;
        try lowerer.emit(.{
            .span = fn_info.span,
            .kind = .{ .assign = .{
                .dest = ir.Place.local(ret_tmp),
                .rvalue = .{ .use = res_op },
                .ssa_origin = lowerer.locals.items[ret_tmp.index()].origin_var,
            } },
        });
        try lowerer.popScope(fn_info.span);
        try lowerer.emitParamExits(fn_info.span);
        lowerer.terminate(.{
            .span = fn_info.span,
            .kind = .{ .return_val = lowerer.operandForPlace(ir.Place.local(ret_tmp), fn_info.ret_type) },
        });
    } else {
        while (lowerer.scopes.items.len > 0) {
            var f = lowerer.scopes.pop().?;
            f.deinit(gpa);
        }
    }

    // Build raw successor edges to compute exact RPO block order!
    var raw_edges: std.ArrayList(Csr(u32).Edge) = .empty;
    defer raw_edges.deinit(gpa);
    for (lowerer.blocks.items, 0..) |blk, bi| {
        const term = blk.terminator orelse ir.Terminator{ .kind = .abort };
        switch (term.kind) {
            .goto => |t| try raw_edges.append(gpa, .{ .from = @intCast(bi), .to = @backingInt(t) }),
            .branch => |br| {
                try raw_edges.append(gpa, .{ .from = @intCast(bi), .to = @backingInt(br.then_bb) });
                try raw_edges.append(gpa, .{ .from = @intCast(bi), .to = @backingInt(br.else_bb) });
            },
            .switch_int => |sw| {
                for (sw.targets) |t| try raw_edges.append(gpa, .{ .from = @intCast(bi), .to = @backingInt(t) });
                try raw_edges.append(gpa, .{ .from = @intCast(bi), .to = @backingInt(sw.otherwise) });
            },
            .return_val, .tail_call, .abort => {},
        }
    }
    var raw_succ = try Csr(u32).buildFromEdges(gpa, lowerer.blocks.items.len, raw_edges.items);
    defer raw_succ.deinit(gpa);

    var rpo = try base.computeRpo(gpa, 0, raw_succ);
    defer rpo.deinit(gpa);

    // Reorder reachable blocks into RPO and remap terminator targets + assign sequential StmtPoints!
    const rpo_count = rpo.rpo_order.len;
    const final_blocks = try gpa.alloc(ir.BasicBlock, rpo_count);
    errdefer gpa.free(final_blocks);

    var succ_edges: std.ArrayList(Csr(u32).Edge) = .empty;
    defer succ_edges.deinit(gpa);
    var pred_edges: std.ArrayList(Csr(u32).Edge) = .empty;
    defer pred_edges.deinit(gpa);

    var next_point: u32 = 0;
    for (rpo.rpo_order, 0..) |old_bb, new_idx| {
        const raw = &lowerer.blocks.items[old_bb];
        const stmts = try gpa.dupe(ir.Stmt, raw.stmts.items);
        for (stmts) |*s| {
            s.point = next_point;
            next_point += 1;
        }
        var term = raw.terminator orelse ir.Terminator{ .kind = .abort };
        term.point = next_point;
        next_point += 1;

        switch (term.kind) {
            .goto => |*t| {
                const nt = rpo.old_to_rpo[@backingInt(t.*)].?;
                t.* = @fromBackingInt(@intCast(nt));
                try succ_edges.append(gpa, .{ .from = @intCast(new_idx), .to = nt });
                try pred_edges.append(gpa, .{ .from = nt, .to = @intCast(new_idx) });
            },
            .branch => |*br| {
                const nt = rpo.old_to_rpo[@backingInt(br.then_bb)].?;
                const ne = rpo.old_to_rpo[@backingInt(br.else_bb)].?;
                br.then_bb = @fromBackingInt(@intCast(nt));
                br.else_bb = @fromBackingInt(@intCast(ne));
                try succ_edges.append(gpa, .{ .from = @intCast(new_idx), .to = nt });
                try pred_edges.append(gpa, .{ .from = nt, .to = @intCast(new_idx) });
                try succ_edges.append(gpa, .{ .from = @intCast(new_idx), .to = ne });
                try pred_edges.append(gpa, .{ .from = ne, .to = @intCast(new_idx) });
            },
            .switch_int => |*sw| {
                var remapped = try gpa.alloc(ir.BlockId, sw.targets.len);
                defer gpa.free(remapped);
                for (sw.targets, 0..) |t, ti| {
                    const nt = rpo.old_to_rpo[@backingInt(t)].?;
                    remapped[ti] = @fromBackingInt(@intCast(nt));
                    try succ_edges.append(gpa, .{ .from = @intCast(new_idx), .to = nt });
                    try pred_edges.append(gpa, .{ .from = nt, .to = @intCast(new_idx) });
                }
                sw.targets = try mod.arena.allocator().dupe(ir.BlockId, remapped);
                const no = rpo.old_to_rpo[@backingInt(sw.otherwise)].?;
                sw.otherwise = @fromBackingInt(@intCast(no));
                try succ_edges.append(gpa, .{ .from = @intCast(new_idx), .to = no });
                try pred_edges.append(gpa, .{ .from = no, .to = @intCast(new_idx) });
            },
            .return_val, .tail_call, .abort => {},
        }

        final_blocks[new_idx] = .{
            .id = @fromBackingInt(@intCast(@as(u32, @intCast(new_idx)))),
            .stmts = stmts,
            .terminator = term,
        };
    }

    out.locals = try lowerer.locals.toOwnedSlice(gpa);
    out.field_paths = try mod.arena.allocator().dupe(ir.Place, lowerer.field_paths.items);
    out.blocks = final_blocks;
    out.succ_csr = try Csr(u32).buildFromEdges(gpa, rpo_count, succ_edges.items);
    out.pred_csr = try Csr(u32).buildFromEdges(gpa, rpo_count, pred_edges.items);
    out.origin_var_count = lowerer.next_origin;
    out.point_count = next_point;
    out.return_local = lowerer.return_local;
    return out;
}

test "lowerToNir produces RPO CFG CSR and sequential statement points" {
    const gpa = std.testing.allocator;
    const src =
        \\fn longest(a: &str, b: &str) -> &str {
        \\    if a.len() >= b.len() { a } else { b }
        \\}
    ;
    var interner = try Interner.init(gpa);
    defer interner.deinit(gpa);
    var diags: base.DiagnosticBag = .{};
    defer diags.deinit(gpa);

    var ast = try syntax.parseSource(gpa, .none, src, &interner, &diags);
    defer ast.deinit(gpa);
    var resolved = try resolve.resolveModule(gpa, &ast, &interner, &diags);
    defer resolved.deinit(gpa);
    var typed = try sema.typecheckModule(gpa, &ast, &resolved, &interner, &diags);
    defer typed.deinit(gpa);
    try std.testing.expect(!diags.hasErrors());

    var nir = try lowerToNir(gpa, &ast, &resolved, &typed, &interner);
    defer nir.deinit(gpa);

    try std.testing.expectEqual(@as(usize, 1), nir.fns.items.len);
    const f = &nir.fns.items[0];
    try std.testing.expect(f.blocks.len >= 4); // entry, then, else, join
    try std.testing.expectEqual(@as(usize, 2), f.succ_csr.slice(0).len); // entry branches to then/else
    try std.testing.expect(f.origin_var_count >= 2);
}
