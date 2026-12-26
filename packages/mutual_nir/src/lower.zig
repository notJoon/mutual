const std = @import("std");
const base = @import("mutual_base");
const syntax = @import("mutual_syntax");
const types = @import("mutual_types");
const resolve = @import("mutual_resolve");
const sema = @import("mutual_sema");
const ir = @import("ir.zig");

const Span = base.Span;
const SymbolId = base.SymbolId;
const Csr = base.Csr;
const Ast = syntax.Ast;
const ast_mod = syntax.ast;
const ResolvedModule = resolve.ResolvedModule;
const TypedModule = sema.TypedModule;
const MonoTypeId = types.MonoTypeId;

pub fn lowerToNir(gpa: std.mem.Allocator, ast: *const Ast, resolved: *const ResolvedModule, typed: *const TypedModule, interner: *const base.Interner) !ir.NirModule {
    var mod = ir.NirModule.init(gpa);
    errdefer mod.deinit(gpa);
    mod.type_arena = &typed.type_arena;
    var traits = typed.def_to_trait.iterator();
    while (traits.next()) |e| try mod.trait_names.put(gpa, e.value_ptr.*, resolved.getDef(e.key_ptr.*).name);

    for (typed.statics.items) |st| {
        const init_val: ir.ConstVal = if (st.init) |ie| switch (ast.exprs.items[ie.index()].kind) {
            .int_lit => |v| .{ .int = v },
            .bool_lit => |b| .{ .bool_val = b },
            else => .{ .int = 0 },
        } else .{ .int = 0 };
        try mod.statics.append(gpa, .{ .id = st.id, .name = st.name, .ty = st.ty, .is_pub = st.is_pub, .init_val = init_val, .span = st.span });
    }

    var call_edges: std.ArrayList(Csr(u32).Edge) = .empty;
    defer call_edges.deinit(gpa);
    for (typed.fns.items) |fi| try mod.fns.append(gpa, try lowerFn(gpa, ast, resolved, typed, interner, &mod, fi, &call_edges));
    mod.call_graph_csr = try Csr(u32).buildFromEdges(gpa, mod.fns.items.len, call_edges.items);
    return mod;
}

const RawBlock = struct { stmts: std.ArrayList(ir.Stmt) = .empty, terminator: ?ir.Terminator = null };
const ScopeFrame = struct { locals: std.ArrayList(ir.NirLocalId) = .empty };

const FnLowerer = struct {
    gpa: std.mem.Allocator,
    ast: *const Ast,
    resolved: *const ResolvedModule,
    typed: *const TypedModule,
    interner: *const base.Interner,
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
        for (self.blocks.items) |*b| b.stmts.deinit(self.gpa);
        self.blocks.deinit(self.gpa);
        for (self.scopes.items) |*s| s.locals.deinit(self.gpa);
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
        const arena = &self.typed.type_arena;
        const props = arena.propsOf(ty);
        const is_view = props.isViewKind();
        const mono = arena.getMono(ty);
        var comps: []const ir.OriginVarId = &.{};
        if (mono == .tuple and is_view) {
            const arr = try self.mod.arena.allocator().alloc(ir.OriginVarId, mono.tuple.len);
            for (mono.tuple, arr) |et, *ov| ov.* = if (arena.isViewKind(et)) self.allocOrigin() else .none;
            comps = arr;
        }
        try self.locals.append(self.gpa, .{
            .id = id, .name = name, .ty = ty, .usage = props.usageGrade(), .is_view = is_view,
            .is_param = is_param, .param_index = param_index, .pass_mode = arena.passModeOf(ty), .is_mut = is_mut,
            .has_drop = mono == .named and arena.getTypeDef(mono.named.def).has_drop,
            .origin_var = if (is_view) self.allocOrigin() else .none,
            .component_origins = comps,
            .content_origin_var = if (mono == .ref_ty and arena.isViewKind(mono.ref_ty.inner)) self.allocOrigin() else .none,
            .span = span,
        });
        return id;
    }

    fn allocTemp(self: *FnLowerer, ty: MonoTypeId, span: Span) !ir.NirLocalId {
        const id = try self.addLocal(.empty, ty, false, 0, true, span);
        if (self.locals.items[id.index()].usage == .linear and self.scopes.items.len > 0)
            try self.scopes.items[self.scopes.items.len - 1].locals.append(self.gpa, id);
        return id;
    }

    fn allocReturnTemp(self: *FnLowerer, ty: MonoTypeId, span: Span) !ir.NirLocalId {
        return self.addLocal(.empty, ty, false, 0, true, span);
    }

    fn emit(self: *FnLowerer, input: ir.Stmt) !void {
        var stmt = input;
        if (@import("builtin").mode != .debug and stmt.kind == .assign and stmt.kind.assign.rvalue == .binary) {
            const op = &stmt.kind.assign.rvalue.binary.op;
            op.* = switch (op.*) { .add => .add_wrap, .sub => .sub_wrap, .mul => .mul_wrap, else => op.* };
        }
        if (self.blocks.items[self.cur_block].terminator != null) return;
        try self.blocks.items[self.cur_block].stmts.append(self.gpa, stmt);
    }

    fn emitAssign(self: *FnLowerer, dest: ir.Place, rvalue: ir.Rvalue, ssa: ir.OriginVarId, span: Span) !void {
        try self.emit(.{ .span = span, .kind = .{ .assign = .{ .dest = dest, .rvalue = rvalue, .ssa_origin = ssa } } });
    }

    fn emitAssignLocal(self: *FnLowerer, lid: ir.NirLocalId, rvalue: ir.Rvalue, span: Span) !void {
        try self.emitAssign(ir.Place.local(lid), rvalue, self.locals.items[lid.index()].origin_var, span);
    }

    fn stageVal(self: *FnLowerer, op: ir.Operand, ty: MonoTypeId, tracked: bool, span: Span) !ir.NirLocalId {
        const tmp = if (tracked) try self.allocTemp(ty, span) else try self.allocReturnTemp(ty, span);
        try self.emitAssignLocal(tmp, .{ .use = op }, span);
        return tmp;
    }

    fn terminate(self: *FnLowerer, term: ir.Terminator) void {
        if (self.blocks.items[self.cur_block].terminator == null) self.blocks.items[self.cur_block].terminator = term;
    }

    fn gotoBb(self: *FnLowerer, bb: u32, span: Span) void {
        self.terminate(.{ .span = span, .kind = .{ .goto = @fromBackingInt(@intCast(bb)) } });
    }

    fn branchBb(self: *FnLowerer, cond: ir.Operand, t: u32, e: u32, span: Span) void {
        self.terminate(.{ .span = span, .kind = .{ .branch = .{ .cond = cond, .then_bb = @fromBackingInt(@intCast(t)), .else_bb = @fromBackingInt(@intCast(e)) } } });
    }

    fn pushScope(self: *FnLowerer) !void { try self.scopes.append(self.gpa, .{}); }

    fn emitLocalExit(self: *FnLowerer, lid: ir.NirLocalId, span: Span) !void {
        if (self.locals.items[lid.index()].usage == .affine) try self.emit(.{ .span = span, .kind = .{ .drop = .{ .local = lid } } });
        try self.emit(.{ .span = span, .kind = .{ .scope_end = lid } });
    }

    fn emitScopeExit(self: *FnLowerer, frame_idx: usize, span: Span) !void {
        var i = self.scopes.items[frame_idx].locals.items.len;
        while (i > 0) { i -= 1; try self.emitLocalExit(self.scopes.items[frame_idx].locals.items[i], span); }
    }

    fn emitScopesDownTo(self: *FnLowerer, depth: usize, span: Span) !void {
        var i = self.scopes.items.len;
        while (i > depth) { i -= 1; try self.emitScopeExit(i, span); }
    }

    fn emitParamExits(self: *FnLowerer, span: Span) !void {
        var pi = self.fn_info.param_locals.len;
        while (pi > 0) {
            pi -= 1;
            const lid: ir.NirLocalId = @fromBackingInt(@intCast(@as(u32, @intCast(pi))));
            if (self.locals.items[lid.index()].pass_mode == .owned) try self.emitLocalExit(lid, span);
        }
    }

    fn emitAllScopesExit(self: *FnLowerer, span: Span) !void {
        try self.emitScopesDownTo(0, span);
        try self.emitParamExits(span);
    }

    fn popScope(self: *FnLowerer, span: Span) !void {
        try self.emitScopeExit(self.scopes.items.len - 1, span);
        var f = self.scopes.pop().?;
        f.locals.deinit(self.gpa);
    }

    fn dupPlace(self: *FnLowerer, root: ir.PlaceRoot, projs: []const ir.Projection) !ir.Place {
        return .{ .root = root, .projs = if (projs.len == 0) &.{} else try self.mod.arena.allocator().dupe(ir.Projection, projs) };
    }

    fn appendProj(self: *FnLowerer, base_p: ir.Place, extra: ir.Projection) !ir.Place {
        const projs = try self.mod.arena.allocator().alloc(ir.Projection, base_p.projs.len + 1);
        @memcpy(projs[0..base_p.projs.len], base_p.projs);
        projs[base_p.projs.len] = extra;
        return .{ .root = base_p.root, .projs = projs };
    }

    fn lowerPlace(self: *FnLowerer, eid: ast_mod.ExprId) anyerror!?ir.Place {
        switch (self.ast.exprs.items[eid.index()].kind) {
            .path => switch (self.resolved.expr_res[eid.index()]) {
                .local => |lid| return if (self.resolve_to_nir.get(lid)) |n| ir.Place.local(n) else null,
                .def => |did| {
                    if (self.typed.def_to_static.get(did)) |sid| return ir.Place.staticVar(sid);
                    if (self.typed.def_to_fn.get(did)) |fid| try self.mod.fn_values.put(self.mod.arena.allocator(), fid, {});
                    return null;
                },
                else => return null,
            },
            .field => |f| {
                const base_p = (try self.lowerPlace(f.base)) orelse return null;
                var list: std.ArrayList(ir.Projection) = .empty;
                defer list.deinit(self.gpa);
                try list.appendSlice(self.gpa, base_p.projs);
                const bty = self.typed.expr_types[f.base.index()];
                if (self.typed.type_arena.getMono(bty) == .ref_ty) try list.append(self.gpa, .deref);
                const fidx = self.findFieldIndex(bty, f.name);
                try list.append(self.gpa, .{ .field = fidx });
                var cont = self.typed.type_arena.getMono(bty);
                if (cont == .ref_ty) cont = self.typed.type_arena.getMono(cont.ref_ty.inner);
                if (cont == .named) for (0..self.typed.type_arena.getTypeDef(cont.named.def).fields.len) |i| {
                    list.items[list.items.len - 1] = .{ .field = @intCast(i) };
                    const cand = ir.Place{ .root = base_p.root, .projs = list.items };
                    for (self.field_paths.items) |k| if (k.eql(cand)) break else {} else try self.field_paths.append(self.gpa, try self.dupPlace(cand.root, cand.projs));
                };
                list.items[list.items.len - 1] = .{ .field = fidx };
                return try self.dupPlace(base_p.root, list.items);
            },
            .index => |ix| {
                _ = try self.lowerExpr(ix.idx);
                var base_p = (try self.lowerPlace(ix.base)) orelse return null;
                if (self.typed.type_arena.getMono(self.typed.expr_types[ix.base.index()]) == .ref_ty) base_p = try self.appendProj(base_p, .deref);
                return try self.appendProj(base_p, .index);
            },
            .unary => |u| {
                if (u.op != .deref) return null;
                const bp = (try self.lowerPlace(u.operand)) orelse ((try self.lowerExpr(u.operand)).place() orelse return null);
                return try self.appendProj(bp, .deref);
            },
            else => return null,
        }
    }

    fn findFieldIndex(self: *const FnLowerer, base_ty: MonoTypeId, fname: SymbolId) u16 {
        var cur = base_ty;
        for (0..4) |_| switch (self.typed.type_arena.getMono(cur)) {
            .ref_ty => |r| cur = r.inner,
            .named => |n| {
                const td = self.typed.type_arena.getTypeDef(n.def);
                if (td.builtin == .mmio_ty and n.args.len >= 1) { cur = n.args[0]; continue; }
                for (td.fields, 0..) |fd, i| if (fd.name == fname) return @intCast(i);
                return 0;
            },
            else => return 0,
        };
        return 0;
    }

    fn operandForPlace(self: *const FnLowerer, p: ir.Place, ty: MonoTypeId) ir.Operand {
        return if (self.typed.type_arena.isCopy(ty)) .{ .copy = p } else .{ .move = p };
    }

    fn snapshotScalar(self: *FnLowerer, eid: ast_mod.ExprId) anyerror!ir.Operand {
        const op = try self.lowerExpr(eid);
        const ty = self.typed.expr_types[eid.index()];
        if (op != .copy) return op;
        const m = self.typed.type_arena.getMono(ty);
        if (m != .int_ty and m != .bool_ty) return op;
        return .{ .copy = ir.Place.local(try self.stageVal(op, ty, true, self.ast.exprs.items[eid.index()].span)) };
    }

    fn lowerBorrow(self: *FnLowerer, place: ir.Place, ty: MonoTypeId, kind: ir.BorrowKind, span: Span) !ir.Operand {
        const dest = try self.allocTemp(ty, span);
        if (kind == .out) self.locals.items[dest.index()].out_target = place;
        const rv: ir.Rvalue = if (place.root == .local and place.projs.len > 0 and place.projs[0] == .deref and self.locals.items[place.root.local.index()].is_view)
            .{ .reborrow = .{ .kind = kind, .source_view = place.root.local, .place = place } }
        else
            .{ .borrow = .{ .kind = kind, .place = place } };
        try self.emitAssignLocal(dest, rv, span);
        return self.operandForPlace(ir.Place.local(dest), ty);
    }

    fn emitViewBorrowTemp(self: *FnLowerer, place: ir.Place, kind: ir.BorrowKind, two_phase: bool, ty: MonoTypeId, span: Span) !ir.NirLocalId {
        const btmp = try self.allocTemp(ty, span);
        self.locals.items[btmp.index()].is_view = true;
        if (self.locals.items[btmp.index()].origin_var == .none) self.locals.items[btmp.index()].origin_var = self.allocOrigin();
        try self.emitAssignLocal(btmp, .{ .borrow = .{ .kind = kind, .place = place, .two_phase = two_phase } }, span);
        return btmp;
    }

    fn lowerExpr(self: *FnLowerer, eid: ast_mod.ExprId) anyerror!ir.Operand {
        const expr = self.ast.exprs.items[eid.index()];
        if (self.typed.implicit_borrows.get(eid)) |ref_ty| {
            const orig_ty = self.typed.expr_types[eid.index()];
            const is_mut = self.typed.type_arena.passModeOf(orig_ty) == .mut_view;
            var p = (try self.lowerPlace(eid)) orelse blk: {
                const tmp = try self.stageVal(try self.lowerExprInner(eid), orig_ty, true, expr.span);
                if (self.scopes.items.len > 0 and self.locals.items[tmp.index()].usage != .linear)
                    try self.scopes.items[self.scopes.items.len - 1].locals.append(self.gpa, tmp);
                break :blk ir.Place.local(tmp);
            };
            if (is_mut) p = try self.appendProj(p, .deref);
            return self.lowerBorrow(p, ref_ty, .shared, expr.span);
        }
        return self.lowerExprInner(eid);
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
            .path, .field, .index => return if (try self.lowerPlace(eid)) |p| self.operandForPlace(p, ty) else .{ .constant = .unit },
            .unary => |u| switch (u.op) {
                .ref_shared, .ref_mut, .ref_out => {
                    const bk: ir.BorrowKind = switch (u.op) { .ref_shared => .shared, .ref_mut => .exclusive, .ref_out => .out, else => unreachable };
                    var place = (try self.lowerPlace(u.operand)) orelse ir.Place.local(try self.stageVal(try self.lowerExpr(u.operand), self.typed.expr_types[u.operand.index()], true, expr.span));
                    if (self.typed.mut_reborrow_exprs.contains(eid)) place = try self.appendProj(place, .deref);
                    if (place.projs.len == 0 and place.root == .local and self.locals.items[place.root.local.index()].is_view)
                        self.locals.items[place.root.local.index()].address_taken = true;
                    return self.lowerBorrow(place, ty, bk, expr.span);
                },
                .deref => {
                    const op_m = self.typed.type_arena.getMono(self.typed.expr_types[u.operand.index()]);
                    if (op_m == .named and self.typed.type_arena.getTypeDef(op_m.named.def).builtin == .box_ty) {
                        if (try self.lowerPlace(u.operand)) |p| if (p.root == .local and p.projs.len == 0) {
                            const dest = try self.allocTemp(ty, expr.span);
                            try self.emit(.{ .span = expr.span, .kind = .{ .box_unbox = .{ .src = p.root.local, .dest = dest, .type_def = op_m.named.def } } });
                            return self.operandForPlace(ir.Place.local(dest), ty);
                        };
                    }
                    return if (try self.lowerPlace(eid)) |p| self.operandForPlace(p, ty) else .{ .constant = .unit };
                },
                .neg, .not => {
                    const ok = self.ast.exprs.items[u.operand.index()].kind;
                    const mt = self.typed.type_arena.getMono(ty);
                    if (u.op == .neg and ok == .int_lit and mt == .int_ty and mt.int_ty.signed) {
                        const mask = @as(u64, std.math.maxInt(u64)) >> @as(u6, @intCast(64 - mt.int_ty.bits));
                        return .{ .constant = .{ .int = (0 -% ok.int_lit) & mask } };
                    }
                    const val = try self.lowerExpr(u.operand);
                    const dest = try self.allocTemp(ty, expr.span);
                    try self.emitAssign(ir.Place.local(dest), if (u.op == .neg) .{ .binary = .{ .operand_ty = ty, .op = .sub, .lhs = .{ .constant = .{ .int = 0 } }, .rhs = val } } else .{ .unary = .{ .operand_ty = ty, .op = .not, .operand = val } }, .none, expr.span);
                    return .{ .copy = ir.Place.local(dest) };
                },
            },
            .binary => |b| {
                switch (b.op) {
                    .assign, .add_assign, .sub_assign, .mul_assign, .div_assign, .rem_assign => {
                        const rhs = try self.lowerExpr(b.rhs);
                        const lp = (try self.lowerPlace(b.lhs)) orelse return .{ .constant = .unit };
                        if (b.op == .assign) {
                            var ssa = ir.OriginVarId.none;
                            if (lp.projs.len == 0 and lp.root == .local and self.locals.items[lp.root.local.index()].is_view) {
                                const l = self.locals.items[lp.root.local.index()];
                                ssa = if (l.address_taken) l.origin_var else self.allocOrigin();
                            }
                            try self.emitAssign(lp, .{ .use = rhs }, ssa, expr.span);
                        } else {
                            const bo: ir.BinOp = switch (b.op) { .add_assign => .add, .sub_assign => .sub, .mul_assign => .mul, .div_assign => .div, .rem_assign => .rem, else => unreachable };
                            try self.emitAssign(lp, .{ .binary = .{ .operand_ty = self.typed.expr_types[b.lhs.index()], .op = bo, .lhs = .{ .copy = lp }, .rhs = rhs } }, .none, expr.span);
                        }
                        return .{ .constant = .unit };
                    },
                    .log_and, .log_or => {
                        const lhs = try self.lowerExpr(b.lhs);
                        const dest = try self.allocTemp(.bool_ty, expr.span);
                        const rhs_bb = try self.newBlock();
                        const join_bb = try self.newBlock();
                        const is_or = b.op == .log_or;
                        try self.emitAssign(ir.Place.local(dest), .{ .use = .{ .constant = .{ .bool_val = is_or } } }, .none, expr.span);
                        self.branchBb(lhs, if (is_or) join_bb else rhs_bb, if (is_or) rhs_bb else join_bb, expr.span);
                        self.cur_block = rhs_bb;
                        try self.emitAssign(ir.Place.local(dest), .{ .use = try self.lowerExpr(b.rhs) }, .none, expr.span);
                        self.gotoBb(join_bb, expr.span);
                        self.cur_block = join_bb;
                        return .{ .copy = ir.Place.local(dest) };
                    },
                    else => {},
                }
                var lhs = try self.snapshotScalar(b.lhs);
                var rhs = try self.lowerExpr(b.rhs);
                switch (b.op) {
                    .eq, .ne, .lt, .le, .gt, .ge => {
                        if (lhs == .move) { const p = lhs.move; lhs = .{ .copy = p }; }
                        if (rhs == .move) { const p = rhs.move; rhs = .{ .copy = p }; }
                    },
                    else => {},
                }
                const dest = try self.allocTemp(ty, expr.span);
                const op: ir.BinOp = switch (b.op) {
                    .add => .add, .add_wrap => .add_wrap, .add_sat => .add_sat, .sub => .sub, .sub_wrap => .sub_wrap, .sub_sat => .sub_sat,
                    .mul => .mul, .mul_wrap => .mul_wrap, .div => .div, .rem => .rem, .eq => .eq, .ne => .ne, .lt => .lt, .le => .le, .gt => .gt, .ge => .ge,
                    .bit_and => .bit_and, .bit_or => .bit_or, .bit_xor => .bit_xor, .shl => .shl, .shr => .shr, else => .add,
                };
                try self.emitAssign(ir.Place.local(dest), .{ .binary = .{ .operand_ty = self.typed.expr_types[b.lhs.index()], .op = op, .lhs = lhs, .rhs = rhs } }, .none, expr.span);
                return .{ .copy = ir.Place.local(dest) };
            },
            .try_op => |inner| {
                const val = try self.lowerExpr(inner);
                const ok_bb = try self.newBlock();
                const err_bb = try self.newBlock();
                self.branchBb(val, ok_bb, err_bb, expr.span);
                self.cur_block = err_bb;
                try self.emitAllScopesExit(expr.span);
                self.terminate(.{ .span = expr.span, .kind = .{ .return_val = val } });
                self.cur_block = ok_bb;
                return self.operandForPlace(ir.Place.local(try self.stageVal(val, ty, true, expr.span)), ty);
            },
            .call => |c| return self.lowerCall(eid, c, ty, expr.span),
            .method_call => |mc| return self.lowerMethodCall(eid, mc, ty, expr.span),
            .struct_lit => |sl| {
                const fields = try self.gpa.alloc(ir.Operand, sl.fields.len);
                defer self.gpa.free(fields);
                for (sl.fields) |f| fields[self.findFieldIndex(ty, f.name)] = try self.snapshotScalar(f.value);
                const dest = try self.allocTemp(ty, expr.span);
                const m = self.typed.type_arena.getMono(ty);
                try self.emitAssignLocal(dest, .{ .aggregate = .{ .type_def = if (m == .named) m.named.def else .none, .fields = try self.mod.arena.allocator().dupe(ir.Operand, fields), .is_view_struct = self.typed.type_arena.isViewKind(ty) } }, expr.span);
                return self.operandForPlace(ir.Place.local(dest), ty);
            },
            .tuple_lit, .array_lit => |elems| {
                const ops = try self.gpa.alloc(ir.Operand, elems.len);
                defer self.gpa.free(ops);
                for (elems, 0..) |e, i| ops[i] = try self.lowerExpr(e);
                const dest = try self.allocTemp(ty, expr.span);
                try self.emitAssignLocal(dest, .{ .aggregate = .{ .fields = try self.mod.arena.allocator().dupe(ir.Operand, ops) } }, expr.span);
                return self.operandForPlace(ir.Place.local(dest), ty);
            },
            .block => |blk| {
                try self.pushScope();
                for (blk.stmts) |sid| switch (self.ast.stmts.items[sid.index()].kind) {
                    .let_stmt => |ls| try self.lowerPatternBind(ls.pattern, if (ls.init) |ie| try self.lowerExpr(ie) else null, self.ast.stmts.items[sid.index()].span),
                    .expr_stmt => |es| _ = try self.lowerExpr(es.expr),
                    .item_stmt => {},
                };
                const res_tmp = try self.stageVal(if (blk.tail) |t| try self.lowerExpr(t) else .{ .constant = .unit }, ty, false, expr.span);
                try self.popScope(expr.span);
                if (self.locals.items[res_tmp.index()].usage == .linear and self.scopes.items.len > 0)
                    try self.scopes.items[self.scopes.items.len - 1].locals.append(self.gpa, res_tmp);
                return self.operandForPlace(ir.Place.local(res_tmp), ty);
            },
            .unsafe_block => |blk| return self.lowerExpr(blk),
            .if_expr => |ife| {
                const cond = try self.lowerExpr(ife.cond);
                const then_bb = try self.newBlock();
                const else_bb = try self.newBlock();
                const join_bb = try self.newBlock();
                const dest = try self.allocTemp(ty, expr.span);
                self.branchBb(cond, then_bb, else_bb, expr.span);
                self.cur_block = then_bb;
                try self.emitAssignLocal(dest, .{ .use = try self.lowerExpr(ife.then_branch) }, expr.span);
                self.gotoBb(join_bb, expr.span);
                self.cur_block = else_bb;
                try self.emitAssignLocal(dest, .{ .use = if (ife.else_branch) |eb| try self.lowerExpr(eb) else .{ .constant = .unit } }, expr.span);
                self.gotoBb(join_bb, expr.span);
                self.cur_block = join_bb;
                return self.operandForPlace(ir.Place.local(dest), ty);
            },
            .match_expr => |me| {
                const scr = try self.snapshotScalar(me.scrutinee);
                const join_bb = try self.newBlock();
                const dest = try self.allocTemp(ty, expr.span);
                const arena = self.mod.arena.allocator();
                const discr = if (scr == .move) ir.Operand{ .copy = scr.move } else scr;
                for (me.arms, 0..) |arm, ai| {
                    const next = try self.newBlock();
                    const res = self.resolved.pat_res[arm.pattern.index()];
                    const val: ?u64 = switch (self.ast.patterns.items[arm.pattern.index()].kind) {
                        .int_lit => |n| n,
                        .bool_lit => |v| @intFromBool(v),
                        else => if (res == .def and self.resolved.getDef(res.def).kind == .variant_def) self.resolved.getDef(res.def).sub_index else null,
                    };
                    if (ai + 1 < me.arms.len or arm.guard != null) if (val) |v| {
                        const matched = try self.newBlock();
                        self.terminate(.{ .span = arm.span, .kind = .{ .switch_int = .{
                            .discr = discr, .discr_ty = self.typed.expr_types[me.scrutinee.index()],
                            .values = try arena.dupe(u64, &.{v}), .targets = try arena.dupe(ir.BlockId, &.{@fromBackingInt(@intCast(matched))}),
                            .otherwise = @fromBackingInt(@intCast(next)),
                        } } });
                        self.cur_block = matched;
                    };
                    try self.pushScope();
                    try self.lowerPatternBind(arm.pattern, scr, arm.span);
                    if (arm.guard) |guard| {
                        const body_bb = try self.newBlock();
                        const fail_bb = try self.newBlock();
                        self.branchBb(try self.lowerExpr(guard), body_bb, fail_bb, arm.span);
                        self.cur_block = fail_bb;
                        try self.emitScopeExit(self.scopes.items.len - 1, arm.span);
                        self.gotoBb(next, arm.span);
                        self.cur_block = body_bb;
                    }
                    try self.emitAssignLocal(dest, .{ .use = try self.lowerExpr(arm.body) }, arm.span);
                    try self.popScope(arm.span);
                    self.gotoBb(join_bb, arm.span);
                    self.cur_block = next;
                }
                self.terminate(.{ .span = expr.span, .kind = .abort });
                self.cur_block = join_bb;
                return self.operandForPlace(ir.Place.local(dest), ty);
            },
            .while_expr => |we| {
                const head = try self.newBlock();
                const body = try self.newBlock();
                const exit = try self.newBlock();
                self.gotoBb(head, expr.span);
                self.cur_block = head;
                self.branchBb(try self.lowerExpr(we.cond), body, exit, expr.span);
                try self.loop_stack.append(self.gpa, .{ .break_bb = exit, .cont_bb = head, .scope_depth = self.scopes.items.len });
                self.cur_block = body;
                _ = try self.lowerExpr(we.body);
                self.gotoBb(head, expr.span);
                _ = self.loop_stack.pop();
                self.cur_block = exit;
                return .{ .constant = .unit };
            },
            .loop_expr => |body_e| {
                const body = try self.newBlock();
                const exit = try self.newBlock();
                self.gotoBb(body, expr.span);
                try self.loop_stack.append(self.gpa, .{ .break_bb = exit, .cont_bb = body, .scope_depth = self.scopes.items.len });
                self.cur_block = body;
                _ = try self.lowerExpr(body_e);
                self.gotoBb(body, expr.span);
                _ = self.loop_stack.pop();
                self.cur_block = exit;
                return .{ .constant = .unit };
            },
            .for_expr => |fe| {
                const iter_op = try self.lowerExpr(fe.iter);
                const head = try self.newBlock();
                const body = try self.newBlock();
                const exit = try self.newBlock();
                self.gotoBb(head, expr.span);
                self.cur_block = head;
                self.branchBb(iter_op, body, exit, expr.span);
                try self.loop_stack.append(self.gpa, .{ .break_bb = exit, .cont_bb = head, .scope_depth = self.scopes.items.len });
                self.cur_block = body;
                try self.pushScope();
                try self.lowerPatternBind(fe.pattern, iter_op, expr.span);
                _ = try self.lowerExpr(fe.body);
                try self.popScope(expr.span);
                self.gotoBb(head, expr.span);
                _ = self.loop_stack.pop();
                self.cur_block = exit;
                return .{ .constant = .unit };
            },
            .closure => |cl| {
                var caps: std.ArrayList(ir.Operand) = .empty;
                defer caps.deinit(self.gpa);
                if (self.typed.expr_closure.get(eid)) |cid| if (self.typed.closure_captures.get(cid)) |entries| for (entries) |ce| {
                    if (self.resolve_to_nir.get(ce.local)) |nlid| {
                        if (!cl.is_move and (ce.mutated or (!ce.moved and !self.typed.type_arena.isCopy(ce.ty)))) {
                            const btmp = try self.emitViewBorrowTemp(ir.Place.local(nlid), if (ce.mutated) .exclusive else .shared, false, ty, expr.span);
                            try caps.append(self.gpa, if (ce.mutated) .{ .move = ir.Place.local(btmp) } else .{ .copy = ir.Place.local(btmp) });
                        } else try caps.append(self.gpa, self.operandForPlace(ir.Place.local(nlid), ce.ty));
                    }
                };
                const dest = try self.allocTemp(ty, expr.span);
                try self.emitAssignLocal(dest, .{ .aggregate = .{ .fields = try self.mod.arena.allocator().dupe(ir.Operand, caps.items), .is_closure = true } }, expr.span);
                return self.operandForPlace(ir.Place.local(dest), ty);
            },
            .return_expr => |rv| {
                const ret_tmp = try self.stageVal(if (rv) |e| try self.lowerExpr(e) else .{ .constant = .unit }, self.fn_info.ret_type, false, expr.span);
                try self.emitAllScopesExit(expr.span);
                self.terminate(.{ .span = expr.span, .kind = .{ .return_val = self.operandForPlace(ir.Place.local(ret_tmp), self.fn_info.ret_type) } });
                return .{ .constant = .unit };
            },
            .break_expr, .continue_expr => {
                if (expr.kind == .break_expr) if (expr.kind.break_expr) |e| { _ = try self.lowerExpr(e); };
                if (self.loop_stack.items.len > 0) {
                    const top = self.loop_stack.items[self.loop_stack.items.len - 1];
                    try self.emitScopesDownTo(top.scope_depth, expr.span);
                    self.gotoBb(if (expr.kind == .break_expr) top.break_bb else top.cont_bb, expr.span);
                }
                return .{ .constant = .unit };
            },
            .become_expr => |be| {
                const inner_e = self.ast.exprs.items[be.index()];
                if (inner_e.kind == .call) {
                    const c = inner_e.kind.call;
                    var callee: ir.CallCallee = .{ .direct = self.fn_info.id };
                    if (self.resolved.expr_res[c.callee.index()] == .def) if (self.typed.def_to_fn.get(self.resolved.expr_res[c.callee.index()].def)) |fid| {
                        callee = .{ .direct = fid };
                        try self.call_edges.append(self.gpa, .{ .from = @backingInt(self.fn_info.id), .to = @backingInt(fid) });
                    };
                    const args = try self.gpa.alloc(ir.Operand, c.args.len);
                    defer self.gpa.free(args);
                    for (c.args, 0..) |a, i| {
                        const raw = try self.lowerExpr(a);
                        const is_vp = if (raw.place()) |p| p.root == .local and p.projs.len == 0 and self.locals.items[p.root.local.index()].is_param and self.locals.items[p.root.local.index()].pass_mode != .owned else true;
                        args[i] = if (is_vp) raw else self.operandForPlace(ir.Place.local(try self.stageVal(raw, self.typed.expr_types[a.index()], false, expr.span)), self.typed.expr_types[a.index()]);
                    }
                    try self.emitAllScopesExit(expr.span);
                    self.terminate(.{ .span = expr.span, .kind = .{ .tail_call = .{ .callee = callee, .type_args = self.typed.call_type_args.get(be) orelse &.{}, .args = try self.mod.arena.allocator().dupe(ir.Operand, args) } } });
                    return .{ .constant = .unit };
                }
                const ret_tmp = try self.stageVal(try self.lowerExpr(be), self.fn_info.ret_type, false, expr.span);
                try self.emitAllScopesExit(expr.span);
                self.terminate(.{ .span = expr.span, .kind = .{ .return_val = self.operandForPlace(ir.Place.local(ret_tmp), self.fn_info.ret_type) } });
                return .{ .constant = .unit };
            },
            .ascribe => |asc| return self.lowerExpr(asc.expr),
        }
    }

    fn lowerCall(self: *FnLowerer, eid: ast_mod.ExprId, c: anytype, ty: MonoTypeId, span: Span) anyerror!ir.Operand {
        const res = self.resolved.expr_res[c.callee.index()];
        if (res == .builtin) switch (res.builtin) {
            .box_new_fn => {
                const dest = try self.allocTemp(ty, span);
                try self.emitAssign(ir.Place.local(dest), .{ .box_new = .{ .inner = if (c.args.len > 0) try self.lowerExpr(c.args[0]) else .{ .constant = .unit } } }, .none, span);
                return .{ .move = ir.Place.local(dest) };
            },
            .unbox_fn => if (c.args.len == 1) {
                const src = if (try self.lowerPlace(c.args[0])) |p| (if (p.root == .local and p.projs.len == 0) p.root.local else try self.stageVal(try self.lowerExpr(c.args[0]), self.typed.expr_types[c.args[0].index()], true, span)) else try self.stageVal(try self.lowerExpr(c.args[0]), self.typed.expr_types[c.args[0].index()], true, span);
                const dest = try self.allocTemp(ty, span);
                try self.emit(.{ .span = span, .kind = .{ .box_unbox = .{ .src = src, .dest = dest } } });
                return self.operandForPlace(ir.Place.local(dest), ty);
            },
            .panic_fn => {
                for (c.args) |a| _ = try self.lowerExpr(a);
                try self.emit(.{ .span = span, .kind = .{ .call = .{ .callee = .{ .intrinsic = .panic_abort }, .args = &.{}, .dest = ir.Place.local(try self.allocTemp(.unit, span)) } } });
                self.terminate(.{ .span = span, .kind = .abort });
                return .{ .constant = .unit };
            },
            else => {},
        };
        var callee: ir.CallCallee = .{ .intrinsic = .panic_abort };
        switch (res) {
            .def => |did| {
                if (self.typed.def_to_fn.get(did)) |fid| {
                    callee = .{ .direct = fid };
                    try self.call_edges.append(self.gpa, .{ .from = @backingInt(self.fn_info.id), .to = @backingInt(fid) });
                } else {
                    const fields = try self.gpa.alloc(ir.Operand, c.args.len);
                    defer self.gpa.free(fields);
                    for (c.args, 0..) |a, i| fields[i] = try self.lowerExpr(a);
                    const dest = try self.allocTemp(ty, span);
                    try self.emitAssignLocal(dest, .{ .aggregate = .{ .variant_index = @intCast(self.resolved.getDef(did).sub_index), .fields = try self.mod.arena.allocator().dupe(ir.Operand, fields), .is_view_struct = self.typed.type_arena.isViewKind(ty) } }, span);
                    return self.operandForPlace(ir.Place.local(dest), ty);
                }
            },
            .local => |lid| if (self.resolve_to_nir.get(lid)) |nlid| {
                const nl = self.locals.items[nlid.index()];
                callee = if (nl.is_param) .{ .indirect_param = nl.param_index } else .{ .indirect_local = nlid };
            },
            else => {},
        }
        const arg_ops = try self.gpa.alloc(ir.Operand, c.args.len);
        defer self.gpa.free(arg_ops);
        for (c.args, 0..) |a, i| {
            const arg = self.ast.exprs.items[a.index()];
            const arg_ty = self.typed.expr_types[a.index()];
            if (callee == .direct and arg.kind == .path and self.typed.type_arena.passModeOf(arg_ty) == .mut_view and self.typed.type_arena.passModeOf(self.typed.getFn(callee.direct).param_types[i]) == .mut_view) {
                if (try self.lowerPlace(a)) |p| { arg_ops[i] = try self.lowerBorrow(.{ .root = p.root, .projs = &.{.deref} }, arg_ty, .exclusive, arg.span); continue; }
            }
            arg_ops[i] = try self.snapshotScalar(a);
        }
        const dest = try self.allocTemp(ty, span);
        try self.emit(.{ .span = span, .kind = .{ .call = .{ .callee = callee, .type_args = self.typed.call_type_args.get(eid) orelse &.{}, .args = try self.mod.arena.allocator().dupe(ir.Operand, arg_ops), .dest = ir.Place.local(dest), .dest_origin = self.locals.items[dest.index()].origin_var } } });
        if (callee == .direct and self.typed.type_arena.propsOf(ty).escape) {
            for (self.typed.getFn(callee.direct).param_types) |param| {
                const pt = self.typed.type_arena.getMono(param);
                if (pt == .ref_ty and !self.typed.type_arena.propsOf(pt.ref_ty.inner).escape) break;
            } else for (c.args, arg_ops) |arg, op| {
                const ak = self.ast.exprs.items[arg.index()].kind;
                if (ak != .unary or (ak.unary.op != .ref_shared and ak.unary.op != .ref_mut and ak.unary.op != .ref_out)) continue;
                if (op.place()) |p| if (p.root == .local and p.projs.len == 0) try self.emit(.{ .span = span, .kind = .{ .scope_end = p.root.local } });
            }
        }
        return self.operandForPlace(ir.Place.local(dest), ty);
    }

    fn lowerMethodCall(self: *FnLowerer, eid: ast_mod.ExprId, mc: anytype, ty: MonoTypeId, span: Span) anyerror!ir.Operand {
        const mname = self.interner.resolve(mc.method);
        var recv_place = try self.lowerPlace(mc.receiver);
        if (recv_place != null and (std.mem.eql(u8, mname, "read") or std.mem.eql(u8, mname, "write")) and self.typed.type_arena.getMono(self.typed.expr_types[mc.receiver.index()]) == .ref_ty)
            recv_place = try self.appendProj(recv_place.?, .deref);
        if (std.mem.eql(u8, mname, "len") or std.mem.eql(u8, mname, "read")) {
            const p = recv_place orelse return .{ .constant = .{ .int = 0 } };
            const rty = if (std.mem.eql(u8, mname, "len")) MonoTypeId.usize_ty else ty;
            const dest = try self.allocTemp(rty, span);
            try self.emitAssign(ir.Place.local(dest), if (std.mem.eql(u8, mname, "len")) .{ .len_of = p } else .{ .mmio_read = p }, .none, span);
            return .{ .copy = ir.Place.local(dest) };
        }
        var reserved: ?ir.NirLocalId = null;
        var args: std.ArrayList(ir.Operand) = .empty;
        defer args.deinit(self.gpa);
        const target = self.typed.method_targets.get(eid);
        const tmode: ?types.PassMode = if (target) |fid| (if (self.typed.getFn(fid).param_types.len > 0) self.typed.type_arena.passModeOf(self.typed.getFn(fid).param_types[0]) else null) else null;
        if (recv_place) |rp| {
            const rty = self.typed.expr_types[mc.receiver.index()];
            const rmode = self.typed.type_arena.passModeOf(rty);
            if (std.mem.eql(u8, mname, "push") or std.mem.eql(u8, mname, "write") or tmode == .mut_view) {
                if (rmode == .mut_view and tmode == .mut_view and rp.projs.len == 0) {
                    try args.append(self.gpa, try self.lowerBorrow(try self.dupPlace(rp.root, &.{.deref}), rty, .exclusive, span));
                } else {
                    const btmp = try self.emitViewBorrowTemp(rp, .exclusive, true, self.typed.receiver_borrows.get(eid) orelse rty, span);
                    reserved = btmp;
                    try args.append(self.gpa, .{ .move = ir.Place.local(btmp) });
                }
            } else if (tmode == .shared_view and rmode != .shared_view) {
                try args.append(self.gpa, try self.lowerBorrow(if (rmode == .mut_view) try self.dupPlace(rp.root, &.{.deref}) else rp, self.typed.receiver_borrows.get(eid) orelse rty, .shared, span));
            } else try args.append(self.gpa, try self.lowerExpr(mc.receiver));
        } else try args.append(self.gpa, try self.lowerExpr(mc.receiver));

        for (mc.args) |a| try args.append(self.gpa, try self.lowerExpr(a));
        if (reserved) |btmp| try self.emit(.{ .span = span, .kind = .{ .activate_two_phase = btmp } });

        const callee: ir.CallCallee = if (std.mem.eql(u8, mname, "push")) .{ .intrinsic = .vec_push } else if (std.mem.eql(u8, mname, "write")) .{ .intrinsic = .mmio_write } else if (target) |fid| blk: {
            try self.call_edges.append(self.gpa, .{ .from = @backingInt(self.fn_info.id), .to = @backingInt(fid) });
            break :blk .{ .direct = fid };
        } else blk: {
            for (self.typed.fns.items) |fi| if (fi.is_method and fi.name == mc.method) {
                try self.call_edges.append(self.gpa, .{ .from = @backingInt(self.fn_info.id), .to = @backingInt(fi.id) });
                break :blk .{ .direct = fi.id };
            };
            break :blk .{ .intrinsic = .vec_push };
        };
        const dest = try self.allocTemp(ty, span);
        try self.emit(.{ .span = span, .kind = .{ .call = .{ .callee = callee, .type_args = self.typed.call_type_args.get(eid) orelse &.{}, .args = try self.mod.arena.allocator().dupe(ir.Operand, args.items), .dest = ir.Place.local(dest), .dest_origin = self.locals.items[dest.index()].origin_var } } });
        if (reserved) |btmp| if (self.typed.type_arena.propsOf(ty).escape) try self.emit(.{ .span = span, .kind = .{ .scope_end = btmp } });
        return self.operandForPlace(ir.Place.local(dest), ty);
    }

    fn stagePatternInput(self: *FnLowerer, init_op: ?ir.Operand, span: Span) !struct { place: ?ir.Place, ty: MonoTypeId } {
        const op = init_op orelse return .{ .place = null, .ty = .unit };
        const op_ty: MonoTypeId = if (op.place()) |p| (if (p.root == .local) self.locals.items[p.root.local.index()].ty else .unit) else .unit;
        return .{ .place = ir.Place.local(try self.stageVal(op, op_ty, false, span)), .ty = op_ty };
    }

    fn lowerPatternBind(self: *FnLowerer, pid: ast_mod.PatternId, init_op: ?ir.Operand, span: Span) anyerror!void {
        const pat = self.ast.patterns.items[pid.index()];
        switch (pat.kind) {
            .literal, .borrow, .alternatives => return error.UnsupportedPattern,
            .wildcard, .int_lit, .bool_lit, .path => {},
            .ident => |id| if (self.resolved.pat_res[pid.index()] == .local) {
                const rlid = self.resolved.pat_res[pid.index()].local;
                const nlid = try self.addLocal(id.name, self.typed.local_types[rlid.index()], false, 0, id.is_mut, pat.span);
                try self.resolve_to_nir.put(self.gpa, rlid, nlid);
                try self.scopes.items[self.scopes.items.len - 1].locals.append(self.gpa, nlid);
                if (init_op) |op| try self.emitAssignLocal(nlid, .{ .use = op }, span);
            },
            .tuple => |elems| for (elems, 0..) |e, i| {
                const eop: ?ir.Operand = if (init_op) |op| switch (op) {
                    .copy => |p| .{ .copy = try self.dupPlace(p.root, &.{.{ .field = @intCast(i) }}) },
                    .move => |p| .{ .move = try self.dupPlace(p.root, &.{.{ .field = @intCast(i) }}) },
                    .constant => op,
                } else null;
                try self.lowerPatternBind(e, eop, span);
            },
            .variant_tuple => |vt| {
                const st = try self.stagePatternInput(init_op, span);
                for (vt.elems, 0..) |e, i| try self.lowerPatternBind(e, if (st.place) |sp| .{ .move = try self.dupPlace(sp.root, &.{.{ .field = @intCast(i) }}) } else null, span);
            },
            .struct_pat => |sp| {
                const st = try self.stagePatternInput(init_op, span);
                for (sp.fields) |f| {
                    const fop: ir.Operand = if (st.place) |p| .{ .copy = try self.dupPlace(p.root, &.{.{ .field = self.findFieldIndex(st.ty, f.name) }}) } else .{ .constant = .{ .int = 0 } };
                    if (f.pattern) |sub| try self.lowerPatternBind(sub, fop, span) else if (self.resolved.fn_locals.get(self.fn_info.def_id)) |locals| for (locals) |rlid| {
                        const li = self.resolved.getLocal(rlid);
                        if (li.name == f.name and li.span.start == f.span.start) {
                            const nlid = try self.addLocal(f.name, self.typed.local_types[rlid.index()], false, 0, false, f.span);
                            try self.resolve_to_nir.put(self.gpa, rlid, nlid);
                            try self.scopes.items[self.scopes.items.len - 1].locals.append(self.gpa, nlid);
                            try self.emitAssignLocal(nlid, .{ .use = fop }, span);
                        }
                    };
                }
            },
        }
    }
};

fn lowerFn(gpa: std.mem.Allocator, ast: *const Ast, resolved: *const ResolvedModule, typed: *const TypedModule, interner: *const base.Interner, mod: *ir.NirModule, fn_info: sema.TypedFnInfo, call_edges: *std.ArrayList(Csr(u32).Edge)) !ir.NirFn {
    var out: ir.NirFn = .{
        .id = fn_info.id, .name = fn_info.name, .span = fn_info.span, .is_pub = fn_info.is_pub, .is_unsafe = fn_info.is_unsafe,
        .is_extern = fn_info.is_extern, .has_body = fn_info.body != null, .generic_param_count = @intCast(fn_info.generic_params.len),
        .param_count = @intCast(fn_info.param_types.len), .ret_type = fn_info.ret_type, .ret_is_view = typed.type_arena.isViewKind(fn_info.ret_type),
        .declared_bounds = fn_info.declared_bounds,
    };
    var l = FnLowerer{ .gpa = gpa, .ast = ast, .resolved = resolved, .typed = typed, .interner = interner, .mod = mod, .fn_info = fn_info, .call_edges = call_edges };
    defer l.deinit();

    for (fn_info.param_locals, 0..) |rlid, pi| {
        const li = resolved.getLocal(rlid);
        const pty = if (pi < fn_info.param_types.len) fn_info.param_types[pi] else MonoTypeId.unit;
        try l.resolve_to_nir.put(gpa, rlid, try l.addLocal(li.name, pty, true, @intCast(pi), li.is_mut, li.span));
    }
    const body_eid = fn_info.body orelse {
        out.locals = try l.locals.toOwnedSlice(gpa);
        out.origin_var_count = l.next_origin;
        return out;
    };

    _ = try l.newBlock();
    try l.pushScope();
    const res_op = try l.lowerExpr(body_eid);
    if (l.blocks.items[l.cur_block].terminator == null) {
        const ret_tmp = try l.stageVal(res_op, fn_info.ret_type, false, fn_info.span);
        l.return_local = ret_tmp;
        try l.popScope(fn_info.span);
        try l.emitParamExits(fn_info.span);
        l.terminate(.{ .span = fn_info.span, .kind = .{ .return_val = l.operandForPlace(ir.Place.local(ret_tmp), fn_info.ret_type) } });
    } else while (l.scopes.items.len > 0) { var f = l.scopes.pop().?; f.locals.deinit(gpa); }

    var raw_edges: std.ArrayList(Csr(u32).Edge) = .empty;
    defer raw_edges.deinit(gpa);
    for (l.blocks.items, 0..) |blk, bi| switch ((blk.terminator orelse ir.Terminator{ .kind = .abort }).kind) {
        .goto => |t| try raw_edges.append(gpa, .{ .from = @intCast(bi), .to = @backingInt(t) }),
        .branch => |br| { try raw_edges.append(gpa, .{ .from = @intCast(bi), .to = @backingInt(br.then_bb) }); try raw_edges.append(gpa, .{ .from = @intCast(bi), .to = @backingInt(br.else_bb) }); },
        .switch_int => |sw| { for (sw.targets) |t| try raw_edges.append(gpa, .{ .from = @intCast(bi), .to = @backingInt(t) }); try raw_edges.append(gpa, .{ .from = @intCast(bi), .to = @backingInt(sw.otherwise) }); },
        else => {},
    };
    var raw_succ = try Csr(u32).buildFromEdges(gpa, l.blocks.items.len, raw_edges.items);
    defer raw_succ.deinit(gpa);
    var rpo = try base.computeRpo(gpa, 0, raw_succ);
    defer rpo.deinit(gpa);

    const final_blocks = try gpa.alloc(ir.BasicBlock, rpo.rpo_order.len);
    errdefer gpa.free(final_blocks);
    var succ_e: std.ArrayList(Csr(u32).Edge) = .empty;
    defer succ_e.deinit(gpa);
    var pred_e: std.ArrayList(Csr(u32).Edge) = .empty;
    defer pred_e.deinit(gpa);
    var next_pt: u32 = 0;

    for (rpo.rpo_order, 0..) |old_bb, ni| {
        const stmts = try gpa.dupe(ir.Stmt, l.blocks.items[old_bb].stmts.items);
        for (stmts) |*s| { s.point = next_pt; next_pt += 1; }
        var term = l.blocks.items[old_bb].terminator orelse ir.Terminator{ .kind = .abort };
        term.point = next_pt;
        next_pt += 1;
        const remap = struct {
            fn go(g: std.mem.Allocator, map: []const ?u32, se: *std.ArrayList(Csr(u32).Edge), pe: *std.ArrayList(Csr(u32).Edge), from: usize, target: *ir.BlockId) !void {
                const nt = map[@backingInt(target.*)].?;
                target.* = @fromBackingInt(@intCast(nt));
                try se.append(g, .{ .from = @intCast(from), .to = nt });
                try pe.append(g, .{ .from = nt, .to = @intCast(from) });
            }
        }.go;
        switch (term.kind) {
            .goto => |*t| try remap(gpa, rpo.old_to_rpo, &succ_e, &pred_e, ni, t),
            .branch => |*br| { try remap(gpa, rpo.old_to_rpo, &succ_e, &pred_e, ni, &br.then_bb); try remap(gpa, rpo.old_to_rpo, &succ_e, &pred_e, ni, &br.else_bb); },
            .switch_int => |*sw| {
                const remapped = try mod.arena.allocator().dupe(ir.BlockId, sw.targets);
                for (remapped) |*t| try remap(gpa, rpo.old_to_rpo, &succ_e, &pred_e, ni, t);
                sw.targets = remapped;
                try remap(gpa, rpo.old_to_rpo, &succ_e, &pred_e, ni, &sw.otherwise);
            },
            else => {},
        }
        final_blocks[ni] = .{ .id = @fromBackingInt(@intCast(@as(u32, @intCast(ni)))), .stmts = stmts, .terminator = term };
    }
    out.locals = try l.locals.toOwnedSlice(gpa);
    out.field_paths = try mod.arena.allocator().dupe(ir.Place, l.field_paths.items);
    out.blocks = final_blocks;
    out.succ_csr = try Csr(u32).buildFromEdges(gpa, rpo.rpo_order.len, succ_e.items);
    out.pred_csr = try Csr(u32).buildFromEdges(gpa, rpo.rpo_order.len, pred_e.items);
    out.origin_var_count = l.next_origin;
    out.point_count = next_pt;
    out.return_local = l.return_local;
    return out;
}

test "lowerToNir produces RPO CFG CSR and sequential statement points" {
    const gpa = std.testing.allocator;
    var interner = try base.Interner.init(gpa);
    defer interner.deinit(gpa);
    var diags: base.DiagnosticBag = .{};
    defer diags.deinit(gpa);
    var ast = try syntax.parseSource(gpa, .none, "fn longest(a: &str, b: &str) -> &str { if a.len() >= b.len() { a } else { b } }", &interner, &diags);
    defer ast.deinit(gpa);
    var resolved = try resolve.resolveModule(gpa, &ast, &interner, &diags);
    defer resolved.deinit(gpa);
    var typed = try sema.typecheckModule(gpa, &ast, &resolved, &interner, &diags);
    defer typed.deinit(gpa);
    try std.testing.expect(!diags.hasErrors());
    var nir_mod = try lowerToNir(gpa, &ast, &resolved, &typed, &interner);
    defer nir_mod.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 1), nir_mod.fns.items.len);
    const f = &nir_mod.fns.items[0];
    try std.testing.expect(f.blocks.len >= 4 and f.point_count > 0);
}
