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

fn negativeInt(ast: *const Ast, eid: ast_mod.ExprId, mt: types.MonoType) ?ir.ConstVal {
    if (mt != .int_ty or !mt.int_ty.signed) return null;
    const n = ast.negativeInt(eid) orelse return null;
    const mask = @as(u64, std.math.maxInt(u64)) >> @as(u6, @intCast(64 - mt.int_ty.bits));
    return .{ .int = (0 -% n) & mask };
}

pub fn lowerToNir(gpa: std.mem.Allocator, ast: *const Ast, resolved: *const ResolvedModule, typed: *const TypedModule, interner: *const base.Interner) !ir.NirModule {
    var mod = ir.NirModule.init(gpa);
    errdefer mod.deinit(gpa);
    mod.type_arena = &typed.type_arena;

    for (typed.statics.items) |st| {
        const init_val: ir.ConstVal = if (st.init) |ie| switch (ast.exprs.items[ie.index()].kind) {
            .int_lit => |v| .{ .int = v },
            .bool_lit => |b| .{ .bool_val = b },
            else => negativeInt(ast, ie, typed.type_arena.getMono(st.ty)) orelse .{ .int = 0 },
        } else .{ .int = 0 };
        try mod.statics.append(gpa, .{ .id = st.id, .name = st.name, .ty = st.ty, .is_pub = st.is_pub, .init_val = init_val, .span = st.span });
    }

    var call_edges: std.ArrayList(Csr(u32).Edge) = .empty;
    defer call_edges.deinit(gpa);
    for (typed.fns.items) |fi| try mod.fns.append(gpa, try lowerFn(gpa, ast, resolved, typed, interner, &mod, fi, null, &call_edges));
    // Each closure body is a function of its own, numbered after the module's (`ClosureInfo.body`).
    const closure_exprs = try gpa.alloc(?ast_mod.ExprId, typed.type_arena.closures.items.len);
    defer gpa.free(closure_exprs);
    @memset(closure_exprs, null);
    var ce_it = typed.expr_closure.iterator();
    while (ce_it.next()) |e| closure_exprs[e.value_ptr.index()] = e.key_ptr.*;
    for (typed.type_arena.closures.items, closure_exprs) |ci, eid_opt| {
        const eid = eid_opt orelse return error.MissingClosureExpr;
        const cl = ast.exprs.items[eid.index()].kind.closure;
        if (ci.owner == .none) {
            try mod.fns.append(gpa, .{ .id = ci.body, .name = .empty, .span = ast.exprs.items[eid.index()].span, .is_closure_body = true });
            continue;
        }
        var fi = typed.getFn(ci.owner).*;
        const has_env = ci.env_type != .unit;
        const ptys = try mod.arena.allocator().alloc(MonoTypeId, ci.param_types.len + @intFromBool(has_env));
        if (has_env) ptys[0] = ci.env_type;
        @memcpy(ptys[@intFromBool(has_env)..], ci.param_types);
        fi.id = ci.body;
        fi.span = ast.exprs.items[eid.index()].span;
        fi.is_pub = false;
        fi.is_extern = false;
        fi.is_instance_method = false;
        fi.dispatch = false;
        fi.param_types = ptys;
        fi.param_locals = &.{};
        fi.ret_type = ci.ret_type;
        fi.declared_bounds = .{};
        fi.body = cl.body;
        try mod.fns.append(gpa, try lowerFn(gpa, ast, resolved, typed, interner, &mod, fi, eid, &call_edges));
    }
    mod.call_graph_csr = try Csr(u32).buildFromEdges(gpa, mod.fns.items.len, call_edges.items);
    mod.dispatch = try dispatchTable(mod.arena.allocator(), ast, resolved, typed);
    return mod;
}

fn dispatchTable(arena: std.mem.Allocator, ast: *const Ast, resolved: *const ResolvedModule, typed: *const TypedModule) ![]const ir.Dispatch {
    var out: std.ArrayList(ir.Dispatch) = .empty;
    for (typed.fns.items) |decl| if (decl.dispatch) {
        const trait = resolved.getDef(resolved.getDef(decl.def_id).parent_def).name;
        var cands: std.ArrayList(@typeInfo(@FieldType(ir.Dispatch, "cands")).pointer.child) = .empty;
        for (typed.trait_impls.items) |ti| if (ti.trait == trait) for (typed.fns.items) |m| {
            if (m.is_instance_method and m.name == decl.name and resolved.getDef(m.def_id).parent_def == ti.impl_def)
                try cands.append(arena, .{ .args = ti.args, .impl_params = ti.generics, .method = m.id });
        };
        // The declaration's type parameters are the trait's, then the method's own.
        const d = resolved.getDef(decl.def_id);
        const own = ast.items.items[resolved.getDef(d.parent_def).ast_item.index()].kind.trait_decl.methods[d.sub_index].generic_params.len;
        try out.append(arena, .{ .decl = decl.id, .trait_params = @intCast(decl.generic_params.len - own), .cands = cands.items });
    };
    return out.items;
}

const RawBlock = struct { stmts: std.ArrayList(ir.Stmt) = .empty, terminator: ?ir.Terminator = null };
const ScopeFrame = struct { statement: bool = false, locals: std.ArrayList(ir.NirLocalId) = .empty };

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
    /// In a closure body: where each captured binding lives in the environment.
    captures: std.AutoHashMapUnmanaged(resolve.LocalId, ir.Place) = .empty,
    /// Parameters, the environment of a closure body included; they are locals `0..n_params`.
    n_params: usize = 0,
    blocks: std.ArrayList(RawBlock) = .empty,
    cur_block: u32 = 0,
    scopes: std.ArrayList(ScopeFrame) = .empty,
    next_origin: u32 = 0,
    loop_stack: std.ArrayList(struct { break_bb: u32, cont_bb: u32, scope_depth: usize, result: ?ir.NirLocalId = null }) = .empty,

    fn deinit(self: *FnLowerer) void {
        self.locals.deinit(self.gpa);
        self.field_paths.deinit(self.gpa);
        self.resolve_to_nir.deinit(self.gpa);
        self.captures.deinit(self.gpa);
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
    fn addCallEdge(self: *FnLowerer, fid: types.FnId) !void {
        try self.call_edges.append(self.gpa, .{ .from = @backingInt(self.fn_info.id), .to = @backingInt(fid) });
    }

    fn addLocal(self: *FnLowerer, name: SymbolId, ty: MonoTypeId, is_param: bool, param_index: u16, is_mut: bool, span: Span) !ir.NirLocalId {
        const id = ir.NirLocalId.from(self.locals.items.len);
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
            .id = id,
            .name = name,
            .ty = ty,
            .usage = props.usageGrade(),
            .is_view = is_view,
            .is_param = is_param,
            .param_index = param_index,
            .pass_mode = arena.passModeOf(ty),
            .is_mut = is_mut,
            .has_drop = mono == .named and arena.getTypeDef(mono.named.def).has_drop,
            .origin_var = if (is_view) self.allocOrigin() else .none,
            .component_origins = comps,
            .content_origin_var = if (mono == .ref_ty and arena.isViewKind(mono.ref_ty.inner)) self.allocOrigin() else .none,
            .span = span,
        });
        return id;
    }

    fn ownsTemp(self: *const FnLowerer, id: ir.NirLocalId) bool {
        const l = self.locals.items[id.index()];
        return l.usage != .copy and l.pass_mode == .owned;
    }

    fn trackInScope(self: *FnLowerer, id: ir.NirLocalId) !void {
        if (self.scopes.items.len > 0) try self.scopes.items[self.scopes.items.len - 1].locals.append(self.gpa, id);
    }

    fn releaseTemp(self: *FnLowerer, id: ir.NirLocalId) void {
        var i = self.scopes.items.len;
        while (i > 0) {
            i -= 1;
            const locals = &self.scopes.items[i].locals;
            if (std.mem.findScalarLast(ir.NirLocalId, locals.items, id)) |idx| {
                _ = locals.orderedRemove(idx);
                return;
            }
        }
    }

    fn allocTemp(self: *FnLowerer, ty: MonoTypeId, span: Span) !ir.NirLocalId {
        const id = try self.addLocal(.empty, ty, false, 0, true, span);
        if (self.ownsTemp(id)) try self.trackInScope(id);
        return id;
    }

    fn emit(self: *FnLowerer, stmt: ir.Stmt) !void {
        // `+ - *` trap on overflow. How mutualc itself was built must not change a program's meaning.
        // No release mode for user programs yet; add a flag that maps these to `*_wrap`.
        if (self.blocks.items[self.cur_block].terminator == null) try self.blocks.items[self.cur_block].stmts.append(self.gpa, stmt);
    }

    fn emitAssign(self: *FnLowerer, dest: ir.Place, rvalue: ir.Rvalue, ssa: ir.OriginVarId, span: Span) !void {
        try self.emit(.{ .span = span, .kind = .{ .assign = .{ .dest = dest, .rvalue = rvalue, .ssa_origin = ssa } } });
    }
    fn emitAssignLocal(self: *FnLowerer, lid: ir.NirLocalId, rvalue: ir.Rvalue, span: Span) !void {
        try self.emitAssign(ir.Place.local(lid), rvalue, self.locals.items[lid.index()].origin_var, span);
    }
    fn stageVal(self: *FnLowerer, op: ir.Operand, ty: MonoTypeId, tracked: bool, span: Span) !ir.NirLocalId {
        const tmp = if (tracked) try self.allocTemp(ty, span) else try self.addLocal(.empty, ty, false, 0, true, span);
        try self.emitAssignLocal(tmp, .{ .use = op }, span);
        return tmp;
    }
    fn emitAggregate(self: *FnLowerer, ty: MonoTypeId, def: types.TypeDefId, variant: u16, fields: []const ir.Operand, is_view: bool, is_closure: bool, span: Span) !ir.Operand {
        const dest = try self.allocTemp(ty, span);
        try self.emitAssignLocal(dest, .{ .aggregate = .{ .type_def = def, .variant_index = variant, .fields = try self.mod.arena.allocator().dupe(ir.Operand, fields), .is_view_struct = is_view, .is_closure = is_closure } }, span);
        return self.operandForPlace(ir.Place.local(dest), ty);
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
    fn pushScope(self: *FnLowerer) !void {
        try self.scopes.append(self.gpa, .{});
    }

    fn emitLocalExit(self: *FnLowerer, lid: ir.NirLocalId, span: Span) !void {
        if (!self.locals.items[lid.index()].guard_binder and self.locals.items[lid.index()].usage == .affine) try self.emit(.{ .span = span, .kind = .{ .drop = .{ .local = lid } } });
        try self.emit(.{ .span = span, .kind = .{ .scope_end = lid } });
    }
    fn emitScopeExit(self: *FnLowerer, idx: usize, span: Span) !void {
        var i = self.scopes.items[idx].locals.items.len;
        while (i > 0) {
            i -= 1;
            try self.emitLocalExit(self.scopes.items[idx].locals.items[i], span);
        }
    }
    fn emitScopesDownTo(self: *FnLowerer, depth: usize, span: Span) !void {
        var i = self.scopes.items.len;
        while (i > depth) {
            i -= 1;
            try self.emitScopeExit(i, span);
        }
    }
    fn emitParamExits(self: *FnLowerer, span: Span) !void {
        var pi = self.n_params;
        while (pi > 0) {
            pi -= 1;
            const lid = ir.NirLocalId.from(pi);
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
    fn emitReturn(self: *FnLowerer, val: ir.Operand, pop_all: bool, span: Span) !ir.NirLocalId {
        const ret_tmp = try self.stageVal(val, self.fn_info.ret_type, false, span);
        if (pop_all) try self.emitAllScopesExit(span) else {
            try self.popScope(span);
            try self.emitParamExits(span);
        }
        self.terminate(.{ .span = span, .kind = .{ .return_val = self.operandForPlace(ir.Place.local(ret_tmp), self.fn_info.ret_type) } });
        return ret_tmp;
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
                .local => |lid| return self.localPlace(lid),
                .def => |did| return if (self.typed.def_to_static.get(did)) |sid| ir.Place.staticVar(sid) else null,
                else => return null,
            },
            .field => |f| {
                if (self.resolved.expr_res[eid.index()] == .def) return null;
                const access = try self.autoDerefs(f.base);
                const base_p = access.place;
                var list: std.ArrayList(ir.Projection) = .empty;
                defer list.deinit(self.gpa);
                try list.appendSlice(self.gpa, base_p.projs);
                const fidx = self.findFieldIndex(access.ty, null, f.name);
                try list.append(self.gpa, .{ .field = .{ .index = fidx } });
                const cont = self.typed.type_arena.getMono(access.ty);
                if (cont == .named) for (0..self.typed.type_arena.getTypeDef(cont.named.def).fields.len) |i| {
                    list.items[list.items.len - 1] = .{ .field = .{ .index = @intCast(i) } };
                    const cand = ir.Place{ .root = base_p.root, .projs = list.items };
                    for (self.field_paths.items) |k| if (k.eql(cand)) break else {} else try self.field_paths.append(self.gpa, try self.dupPlace(cand.root, cand.projs));
                };
                list.items[list.items.len - 1] = .{ .field = .{ .index = fidx } };
                return try self.dupPlace(base_p.root, list.items);
            },
            .index => |ix| {
                const idx = try self.stageVal(try self.lowerExpr(ix.idx), self.typed.expr_types[ix.idx.index()], true, self.ast.exprs.items[ix.idx.index()].span);
                const base_p = (try self.autoDerefs(ix.base)).place;
                return try self.appendProj(base_p, .{ .index = idx });
            },
            .unary => |u| {
                if (u.op != .deref) return null;
                const bp = (try self.lowerPlace(u.operand)) orelse ((try self.lowerExpr(u.operand)).place() orelse return null);
                return try self.appendProj(bp, .deref);
            },
            else => return null,
        }
    }

    fn autoDerefs(self: *FnLowerer, eid: ast_mod.ExprId) !struct { place: ir.Place, ty: MonoTypeId } {
        var place = try self.lowerPlaceOrStage(eid);
        var ty = self.typed.expr_types[eid.index()];
        for (0..8) |_| {
            ty = self.typed.type_arena.autoDerefInner(ty) orelse break;
            place = try self.appendProj(place, .deref);
        }
        return .{ .place = place, .ty = ty };
    }

    /// A binding of this function, or a capture of the closure body being lowered.
    fn localPlace(self: *const FnLowerer, lid: resolve.LocalId) ?ir.Place {
        if (self.resolve_to_nir.get(lid)) |n| return ir.Place.local(n);
        return self.captures.get(lid);
    }

    /// Type of the lowered operand (the borrowed type when sema inserted an implicit borrow).
    fn valueType(self: *const FnLowerer, eid: ast_mod.ExprId) MonoTypeId {
        return self.typed.implicit_borrows.get(eid) orelse self.typed.expr_types[eid.index()];
    }

    /// A non-place base (e.g. a call result) is evaluated once into a tracked temp, so the
    /// expression is not dropped and a linear temporary is still owed at scope end.
    fn lowerPlaceOrStage(self: *FnLowerer, eid: ast_mod.ExprId) anyerror!ir.Place {
        if (try self.lowerPlace(eid)) |p| return p;
        const ty = self.typed.expr_types[eid.index()];
        const tmp = try self.stageVal(try self.lowerExpr(eid), ty, false, self.ast.exprs.items[eid.index()].span);
        // A nested reference initializer (&&x) stores its inner reference with the binding.
        const depth = self.scopes.items.len - 1;
        const kind = self.ast.exprs.items[eid.index()].kind;
        if (self.scopes.items[depth].statement and kind == .unary and kind.unary.op == .ref_shared)
            try self.scopes.items[depth - 1].locals.append(self.gpa, tmp)
        else
            try self.trackInScope(tmp);
        return ir.Place.local(tmp);
    }

    fn findFieldIndex(self: *const FnLowerer, base_ty: MonoTypeId, variant: ?u16, fname: SymbolId) u16 {
        var cur = base_ty;
        const arena = &self.typed.type_arena;
        for (0..4) |_| {
            cur = arena.autoDerefInner(cur) orelse {
                const m = arena.getMono(cur);
                if (m != .named) return 0;
                const td = arena.getTypeDef(m.named.def);
                for (if (variant) |v| td.variants[v].fields else td.fields, 0..) |fd, i| {
                    if (fd.name == fname) return @intCast(i);
                }
                return 0;
            };
        }
        return 0;
    }

    fn operandForPlace(self: *const FnLowerer, p: ir.Place, ty: MonoTypeId) ir.Operand {
        return if (self.typed.type_arena.isCopy(ty)) .{ .copy = p } else .{ .move = p };
    }

    fn snapshotScalar(self: *FnLowerer, eid: ast_mod.ExprId) anyerror!ir.Operand {
        const op = try self.lowerExpr(eid);
        const ty = self.valueType(eid);
        const m = self.typed.type_arena.getMono(ty);
        return if (op == .copy and (m == .int_ty or m == .bool_ty)) .{ .copy = ir.Place.local(try self.stageVal(op, ty, true, self.ast.exprs.items[eid.index()].span)) } else op;
    }

    /// An argument that moves out of a named place is moved when it is evaluated, not when the
    /// call runs, so a later argument of the same call cannot still read or borrow that place.
    fn lowerArg(self: *FnLowerer, eid: ast_mod.ExprId) anyerror!ir.Operand {
        const op = try self.snapshotScalar(eid);
        // Passing a view on keeps its identity (an `&out` parameter stays the caller's slot).
        if (self.typed.type_arena.getMono(self.valueType(eid)) == .ref_ty) return op;
        if (op != .move or (op.move.root == .local and op.move.projs.len == 0 and self.locals.items[op.move.root.local.index()].name == .empty)) return op;
        return .{ .move = ir.Place.local(try self.stageVal(op, self.valueType(eid), true, self.ast.exprs.items[eid.index()].span)) };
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

    fn lowerFor(self: *FnLowerer, fe: anytype, elem: MonoTypeId, span: Span) anyerror!ir.Operand {
        const iter = self.ast.exprs.items[fe.iter.index()].kind;
        const counter_ty = if (iter == .range_expr) elem else .usize_ty;
        // Snapshot both endpoints (or the sequence view and length) before entering the loop.
        var seq: ?ir.Place = null;
        const index = try self.stageVal(if (iter == .range_expr) try self.lowerExpr(iter.range_expr.start) else .{ .constant = .{ .int = 0 } }, counter_ty, true, span);
        const limit = try self.allocTemp(counter_ty, span);
        if (iter == .range_expr) {
            try self.emitAssignLocal(limit, .{ .use = try self.lowerExpr(iter.range_expr.end) }, span);
        } else {
            const view = try self.stageVal(try self.lowerExpr(fe.iter), self.valueType(fe.iter), true, span);
            seq = try self.appendProj(ir.Place.local(view), .deref);
            try self.emitAssignLocal(limit, .{ .len_of = seq.? }, span);
        }

        const head = try self.newBlock();
        const body = try self.newBlock();
        const step = try self.newBlock();
        const exit = try self.newBlock();
        self.gotoBb(head, span);
        self.cur_block = head;
        const current: ir.Operand = .{ .copy = ir.Place.local(index) };
        const more = try self.allocTemp(.bool_ty, span);
        try self.emitAssignLocal(more, .{ .binary = .{ .operand_ty = counter_ty, .op = .lt, .lhs = current, .rhs = .{ .copy = ir.Place.local(limit) } } }, span);
        self.branchBb(.{ .copy = ir.Place.local(more) }, body, exit, span);

        self.cur_block = body;
        try self.loop_stack.append(self.gpa, .{ .break_bb = exit, .cont_bb = step, .scope_depth = self.scopes.items.len, .result = null });
        try self.pushScope();
        const value = if (seq) |p| try self.lowerBorrow(try self.appendProj(p, .{ .index = index }), elem, if (self.typed.type_arena.passModeOf(elem) == .mut_view) .exclusive else .shared, span) else current;
        try self.lowerPatternBind(fe.pattern, value, elem, false, span);
        _ = try self.lowerExpr(fe.body);
        try self.popScope(span);
        _ = self.loop_stack.pop();
        self.gotoBb(step, span);
        self.cur_block = step;
        try self.emitAssignLocal(index, .{ .binary = .{ .operand_ty = counter_ty, .op = .add, .lhs = current, .rhs = .{ .constant = .{ .int = 1 } } } }, span);
        self.gotoBb(head, span);
        self.cur_block = exit;
        return .{ .constant = .unit };
    }

    fn lowerLoop(self: *FnLowerer, cond_e: ?ast_mod.ExprId, body_e: ast_mod.ExprId, ty: MonoTypeId, span: Span) anyerror!ir.Operand {
        // `loop { ... break v ... }` has the value of its `break`s; they store into `result`.
        const m = self.typed.type_arena.getMono(ty);
        const result: ?ir.NirLocalId = if (cond_e == null and m != .unit and m != .never and m != .err_ty) try self.allocTemp(ty, span) else null;
        const head = try self.newBlock();
        const body = if (cond_e != null) try self.newBlock() else head;
        const exit = try self.newBlock();
        self.gotoBb(head, span);
        if (cond_e != null) {
            self.cur_block = head;
            self.branchBb(try self.lowerExpr(cond_e.?), body, exit, span);
        }
        try self.loop_stack.append(self.gpa, .{ .break_bb = exit, .cont_bb = head, .scope_depth = self.scopes.items.len, .result = result });
        self.cur_block = body;
        _ = try self.lowerExpr(body_e);
        self.gotoBb(head, span);
        _ = self.loop_stack.pop();
        self.cur_block = exit;
        return if (result) |r| self.operandForPlace(ir.Place.local(r), ty) else .{ .constant = .unit };
    }

    fn lowerExpr(self: *FnLowerer, eid: ast_mod.ExprId) anyerror!ir.Operand {
        const expr = self.ast.exprs.items[eid.index()];
        if (self.typed.implicit_borrows.get(eid)) |ref_ty| {
            const orig_ty = self.typed.expr_types[eid.index()];
            var p = (try self.lowerPlace(eid)) orelse blk: {
                const tmp = try self.stageVal(try self.lowerExprInner(eid), orig_ty, false, expr.span);
                try self.trackInScope(tmp);
                break :blk ir.Place.local(tmp);
            };
            if (self.typed.type_arena.passModeOf(orig_ty) == .mut_view) p = try self.appendProj(p, .deref);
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
            .string_lit => |s| return .{ .constant = .{ .str_val = try self.mod.arena.allocator().dupe(u8, self.interner.resolve(s)) } },
            .unit_lit => return .{ .constant = .unit },
            .path, .field, .index => {
                if (try self.lowerPlace(eid)) |p| return self.operandForPlace(p, ty);
                // A named function as a value.
                if (self.resolved.expr_res[eid.index()] == .def) if (self.typed.def_to_fn.get(self.resolved.expr_res[eid.index()].def)) |fid| {
                    try self.addCallEdge(fid);
                    const dest = try self.allocTemp(ty, expr.span);
                    try self.emitAssignLocal(dest, .{ .fn_ref = .{ .fn_id = fid, .type_args = self.typed.callArgs(eid) } }, expr.span);
                    return .{ .copy = ir.Place.local(dest) };
                };
                // A payload-free variant is a value of its enum, not unit.
                if (expr.kind == .path) if (self.variantOf(self.resolved.expr_res[eid.index()])) |vi| return self.emitAggregate(ty, .none, vi, &.{}, false, false, expr.span);
                return .{ .constant = .unit };
            },
            .unsafe_block => |blk| return self.lowerExpr(blk),
            .ascribe => |asc| return self.lowerExpr(asc.expr),
            .unary => |u| switch (u.op) {
                .ref_shared, .ref_mut, .ref_out => {
                    const bk: ir.BorrowKind = switch (u.op) {
                        .ref_shared => .shared,
                        .ref_mut => .exclusive,
                        .ref_out => .out,
                        else => unreachable,
                    };
                    var place = try self.lowerPlaceOrStage(u.operand);
                    if (self.typed.mut_reborrow_exprs.contains(eid)) place = try self.appendProj(place, .deref);
                    return self.lowerBorrow(place, ty, bk, expr.span);
                },
                .deref => {
                    const arena = &self.typed.type_arena;
                    const m = arena.getMono(self.typed.expr_types[u.operand.index()]);
                    if (m == .named and arena.getTypeDef(m.named.def).builtin == .box_ty and !arena.isCopy(ty))
                        return self.lowerUnbox(u.operand, ty, true, expr.span);
                    const p = (try self.lowerPlace(eid)) orelse return .{ .constant = .unit };
                    return self.operandForPlace(p, ty);
                },
                .neg, .not => {
                    if (negativeInt(self.ast, eid, self.typed.type_arena.getMono(ty))) |v| return .{ .constant = v };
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
                        const lp = (try self.lowerPlace(b.lhs)) orelse return error.UnsupportedOperand;
                        if (b.op == .assign) {
                            try self.emitAssign(lp, .{ .use = rhs }, .none, expr.span);
                        } else {
                            const bo: ir.BinOp = switch (b.op) {
                                .add_assign => .add,
                                .sub_assign => .sub,
                                .mul_assign => .mul,
                                .div_assign => .div,
                                .rem_assign => .rem,
                                else => unreachable,
                            };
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
                    .bit_and => .bit_and,
                    .bit_or => .bit_or,
                    .bit_xor => .bit_xor,
                    .shl => .shl,
                    .shr => .shr,
                    else => return error.UnsupportedOperand,
                };
                try self.emitAssign(ir.Place.local(dest), .{ .binary = .{ .operand_ty = self.typed.expr_types[b.lhs.index()], .op = op, .lhs = lhs, .rhs = rhs } }, .none, expr.span);
                return .{ .copy = ir.Place.local(dest) };
            },
            .try_op => |inner| {
                const carrier = self.valueType(inner);
                const named = self.typed.type_arena.getMono(carrier).named;
                const option = self.typed.type_arena.getTypeDef(named.def).builtin == .option_ty;
                // Consume the carrier once. Each branch takes its entire active payload.
                const src = ir.Place.local(try self.stageVal(try self.lowerExpr(inner), carrier, false, expr.span));
                const success = try self.newBlock();
                try self.emitSwitch(.{ .copy = src }, carrier, if (option) &.{0} else &.{1}, success, expr.span);
                const ret = self.fn_info.ret_type;
                const fields: []const ir.Operand = if (option) &.{} else &.{self.operandForPlace(try self.appendProj(src, .{ .field = .{ .index = 0, .variant = 1 } }), named.args[1])};
                const failure = try self.emitAggregate(ret, .none, if (option) 0 else 1, fields, self.typed.type_arena.isViewKind(ret), false, expr.span);
                _ = try self.emitReturn(failure, true, expr.span);
                self.cur_block = success;
                const payload = try self.appendProj(src, .{ .field = .{ .index = 0, .variant = @intFromBool(option) } });
                const value = try self.stageVal(self.operandForPlace(payload, ty), ty, true, expr.span);
                return self.operandForPlace(ir.Place.local(value), ty);
            },
            .call => |c| return self.lowerCall(eid, c, ty, expr.span),
            .method_call => |mc| return self.lowerMethodCall(eid, mc, ty, expr.span),
            .array_repeat => |ar| {
                const m = self.typed.type_arena.getMono(ty);
                const n: usize = if (m == .array) @intCast(m.array.len) else 0;
                // Evaluated once, then copied into every element.
                const ety = self.typed.expr_types[ar.elem.index()];
                const tmp = try self.stageVal(try self.lowerExpr(ar.elem), ety, false, expr.span);
                const ops = try self.gpa.alloc(ir.Operand, n);
                defer self.gpa.free(ops);
                for (ops) |*o| o.* = .{ .copy = ir.Place.local(tmp) };
                return self.emitAggregate(ty, .none, 0, ops, false, false, expr.span);
            },
            .tuple_lit, .array_lit => |elems| {
                const ops = try self.gpa.alloc(ir.Operand, elems.len);
                defer self.gpa.free(ops);
                for (elems, 0..) |e, i| ops[i] = try self.lowerExpr(e);
                return self.emitAggregate(ty, .none, 0, ops, false, false, expr.span);
            },
            .block => |blk| {
                try self.pushScope();
                for (blk.stmts) |sid| {
                    const stmt = self.ast.stmts.items[sid.index()];
                    try self.scopes.append(self.gpa, .{ .statement = true });
                    switch (stmt.kind) {
                        .let_stmt => |ls| {
                            const init = if (ls.init) |ie| try self.lowerExpr(ie) else null;
                            // Only the pattern bindings survive the initializer statement.
                            const depth = self.scopes.items.len - 1;
                            const before = self.scopes.items[depth].locals.items.len;
                            try self.lowerPatternBind(ls.pattern, init, if (ls.init) |ie| self.valueType(ie) else null, false, stmt.span);
                            const scope = &self.scopes.items[depth];
                            try self.scopes.items[depth - 1].locals.appendSlice(self.gpa, scope.locals.items[before..]);
                            scope.locals.shrinkRetainingCapacity(before);
                        },
                        .expr_stmt => |es| _ = try self.lowerExpr(es.expr),
                        .item_stmt => {},
                    }
                    try self.popScope(stmt.span);
                }
                const res_tmp = try self.stageVal(if (blk.tail) |t| try self.lowerExpr(t) else .{ .constant = .unit }, ty, false, expr.span);
                try self.popScope(expr.span);
                if (self.ownsTemp(res_tmp)) try self.trackInScope(res_tmp);
                return self.operandForPlace(ir.Place.local(res_tmp), ty);
            },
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
                // Arms with `&x`/`&mut x` binders view the scrutinee where it lives (`match *b` on a
                // Box must not move the contents out first).
                // So do arms whose binders only copy: `match *b { Num(v) -> v }` must not unbox (rule 29).
                const in_place = for (me.arms) |arm| (if (self.patBorrows(arm.pattern)) break true) else false or
                    for (me.arms) |arm| (if (self.patMovesOwned(arm.pattern)) break false) else true;
                const scalar = switch (self.typed.type_arena.getMono(self.typed.expr_types[me.scrutinee.index()])) {
                    .int_ty, .bool_ty, .char_ty => true,
                    else => false,
                };
                const scr_place = if (in_place and !scalar) try self.lowerPlace(me.scrutinee) else null;
                // Destructuring a linear value discharges it even when its payload is Copy.
                const scr_ty = self.typed.expr_types[me.scrutinee.index()];
                const scr: ir.Operand = if (scr_place) |p|
                    if (self.typed.type_arena.isLinear(scr_ty)) .{ .move = p } else .{ .copy = p }
                else
                    try self.snapshotScalar(me.scrutinee);
                const join_bb = try self.newBlock();
                const dest = try self.allocTemp(ty, expr.span);
                const discr = if (scr == .move) ir.Operand{ .copy = scr.move } else scr;
                for (me.arms, 0..) |arm, ai| {
                    const next = try self.newBlock();
                    if (ai + 1 < me.arms.len or arm.guard != null) if (try self.headValues(arm.pattern)) |vals|
                        try self.emitSwitch(discr, self.typed.expr_types[me.scrutinee.index()], vals, next, arm.span);
                    // Refutable sub-patterns (`S(R)`, `(1, _)`, `S(R | G)`) test their components too.
                    if (scr.place()) |sp| try self.emitSubTests(arm.pattern, sp, self.typed.expr_types[me.scrutinee.index()], next, arm.span);
                    try self.pushScope();
                    if (arm.guard) |guard| {
                        // The guard sees read-only copies; the arm only moves out of the scrutinee once it commits.
                        // The scrutinee is held by a shared borrow while the guard runs, so the guard cannot change it.
                        const hold: ?ir.Operand = if (scr.place()) |sp| (if (self.typed.guard_refs.get(eid)) |rt| try self.lowerBorrow(sp, rt, .shared, arm.span) else null) else null;
                        try self.lowerPatternBind(arm.pattern, scr, scr_ty, true, arm.span);
                        const body_bb = try self.newBlock();
                        const fail_bb = try self.newBlock();
                        self.branchBb(try self.lowerExpr(guard), body_bb, fail_bb, arm.span);
                        self.cur_block = fail_bb;
                        if (hold) |h| try self.emitAssignLocal(try self.allocTemp(self.typed.guard_refs.get(eid).?, arm.span), .{ .use = .{ .copy = h.place().? } }, arm.span);
                        try self.emitScopeExit(self.scopes.items.len - 1, arm.span);
                        self.gotoBb(next, arm.span);
                        self.cur_block = body_bb;
                        if (hold) |h| try self.emitAssignLocal(try self.allocTemp(self.typed.guard_refs.get(eid).?, arm.span), .{ .use = .{ .copy = h.place().? } }, arm.span);
                        try self.popScope(arm.span);
                        try self.pushScope();
                    }
                    try self.lowerPatternBind(arm.pattern, scr, scr_ty, false, arm.span);
                    try self.emitAssignLocal(dest, .{ .use = try self.lowerExpr(arm.body) }, arm.span);
                    try self.popScope(arm.span);
                    self.gotoBb(join_bb, arm.span);
                    self.cur_block = next;
                }
                self.terminate(.{ .span = expr.span, .kind = .abort });
                self.cur_block = join_bb;
                return self.operandForPlace(ir.Place.local(dest), ty);
            },
            .while_expr => |we| return self.lowerLoop(we.cond, we.body, ty, expr.span),
            .loop_expr => |body_e| return self.lowerLoop(null, body_e, ty, expr.span),
            .for_expr => |fe| return self.lowerFor(fe, self.typed.for_elements.get(eid).?, expr.span),
            .closure => {
                // The environment: each capture copied, moved, or borrowed (rule 35), in capture order.
                const cid = self.typed.expr_closure.get(eid) orelse return error.MissingClosureExpr;
                const ci = self.typed.type_arena.getClosure(cid);
                const entries = self.typed.closure_captures.get(cid) orelse &.{};
                const caps = try self.mod.arena.allocator().alloc(ir.Operand, entries.len);
                for (entries, caps, 0..) |ce, *op, i| {
                    const p = self.localPlace(ce.local) orelse return error.MissingCapture;
                    op.* = switch (ce.mode) {
                        .by_ref => try self.lowerBorrow(p, ci.field_types[i], .shared, expr.span),
                        .by_mut => try self.lowerBorrow(p, ci.field_types[i], .exclusive, expr.span),
                        .copy, .by_value => self.operandForPlace(p, ce.ty),
                    };
                }
                const dest = try self.allocTemp(ty, expr.span);
                try self.emitAssignLocal(dest, .{ .aggregate = .{ .fields = caps, .is_closure = true, .body = ci.body } }, expr.span);
                return self.operandForPlace(ir.Place.local(dest), ty);
            },
            .return_expr => |rv| {
                _ = try self.emitReturn(if (rv) |e| try self.lowerExpr(e) else .{ .constant = .unit }, true, expr.span);
                return .{ .constant = .unit };
            },
            .break_expr, .continue_expr => {
                if (expr.kind == .break_expr) if (expr.kind.break_expr) |e| {
                    const v = try self.lowerExpr(e);
                    if (self.loop_stack.items.len > 0) if (self.loop_stack.items[self.loop_stack.items.len - 1].result) |r| try self.emitAssignLocal(r, .{ .use = v }, expr.span);
                };
                if (self.loop_stack.items.len > 0) {
                    const top = self.loop_stack.items[self.loop_stack.items.len - 1];
                    try self.emitScopesDownTo(top.scope_depth, expr.span);
                    self.gotoBb(if (expr.kind == .break_expr) top.break_bb else top.cont_bb, expr.span);
                }
                return .{ .constant = .unit };
            },
            .become_expr => |be| {
                const inner_e = self.ast.exprs.items[be.index()];
                if (inner_e.kind == .method_call and self.resolved.expr_res[be.index()] == .def)
                    return self.lowerAssociated(be, inner_e.kind.method_call.args, .never, expr.span, true);
                if (self.typed.method_targets.get(be)) |target| {
                    try self.addCallEdge(target.id);
                    return self.lowerCallArgs(be, .{ .direct = target.id }, null, inner_e.kind.method_call.args, .never, expr.span, true);
                }
                if (inner_e.kind != .call) {
                    _ = try self.emitReturn(try self.lowerExpr(be), true, expr.span);
                    return .{ .constant = .unit };
                }
                const c = inner_e.kind.call;
                // Only a named function or a function value held in a local can be the target; anything
                // else is an ordinary call followed by a return.
                const callee_opt: ?ir.CallCallee = switch (self.resolved.expr_res[c.callee.index()]) {
                    .def => |did| if (self.typed.def_to_fn.get(did)) |fid| blk: {
                        try self.addCallEdge(fid);
                        break :blk ir.CallCallee{ .direct = fid };
                    } else null,
                    // A `fn` pointer (rule 40; sema rejects closures and other callables). The value is
                    // staged like an argument: its own local ends with the frame.
                    else => blk: {
                        const cty = self.typed.expr_types[c.callee.index()];
                        const m = self.typed.type_arena.getMono(cty);
                        if (m != .fn_mono or m.fn_mono.callable != .fn_ptr) break :blk null;
                        const fv = try self.lowerExpr(c.callee);
                        break :blk try self.indirectCallee(ir.Place.local(try self.stageVal(fv, cty, false, expr.span)), cty);
                    },
                };
                const callee = callee_opt orelse {
                    _ = try self.emitReturn(try self.lowerExpr(be), true, expr.span);
                    return .{ .constant = .unit };
                };
                return self.lowerCallArgs(be, callee, null, c.args, .never, expr.span, true);
            },
        }
    }

    /// The callee of a call through a value. Views and Boxes in front of the callable are looked through
    /// (rule 33). A closure whose type is known here is called directly: its body gets the environment
    /// as a view of the closure (`shared`, `mut`) or the closure itself (`once`), so the borrow checker
    /// sees both the borrow of the closure and the body's own summary. Anything else (a `fn` pointer, a
    /// `dyn`, a type parameter with an arrow bound) is called through the value at run time.
    fn valueCallee(self: *FnLowerer, callee_e: ast_mod.ExprId, span: Span) !struct { callee: ir.CallCallee, env: ?ir.Operand = null } {
        const arena = &self.typed.type_arena;
        var p = try self.lowerPlaceOrStage(callee_e);
        var cty = self.typed.expr_types[callee_e.index()];
        for (0..4) |_| switch (arena.getMono(cty)) {
            .ref_ty => |r| {
                p = try self.appendProj(p, .deref);
                cty = r.inner;
            },
            .named => |n| if (arena.getTypeDef(n.def).builtin == .box_ty and n.args.len == 1) {
                p = try self.appendProj(p, .deref);
                cty = n.args[0];
            } else break,
            else => break,
        };
        if (arena.getMono(cty) == .closure) {
            const ci = arena.getClosure(arena.getMono(cty).closure.id);
            try self.addCallEdge(ci.body);
            const env: ?ir.Operand = if (ci.env_type == .unit) null else switch (ci.kind) {
                .fn_shared => try self.lowerBorrow(p, ci.env_type, .shared, span),
                .fn_mut => try self.lowerBorrow(p, ci.env_type, .exclusive, span),
                .fn_once => .{ .move = p },
            };
            return .{ .callee = .{ .direct = ci.body }, .env = env };
        }
        return .{ .callee = try self.indirectCallee(p, cty) };
    }

    fn indirectCallee(self: *FnLowerer, p: ir.Place, ty: MonoTypeId) !ir.CallCallee {
        const arena = &self.typed.type_arena;
        const kind: types.FnTraitKind, const params: []const MonoTypeId = switch (arena.getMono(ty)) {
            .fn_mono => |f| .{ f.kind, f.params },
            .type_param => |tp| blk: {
                if (tp.index >= self.fn_info.generic_params.len) return error.UnsupportedOperand;
                const bound = self.fn_info.generic_params[tp.index].callable_bound orelse return error.UnsupportedOperand;
                break :blk .{ bound.kind, bound.params };
            },
            else => return error.UnsupportedOperand,
        };
        const modes = try self.mod.arena.allocator().alloc(types.PassMode, params.len);
        for (modes, params) |*mode, param| mode.* = arena.passModeOf(param);
        return .{ .value = .{ .place = p, .kind = kind, .param_modes = modes } };
    }

    fn emitCallStmt(self: *FnLowerer, eid: ast_mod.ExprId, callee: ir.CallCallee, args: []const ir.Operand, ty: MonoTypeId, span: Span) !ir.NirLocalId {
        const dest = try self.allocTemp(ty, span);
        try self.emit(.{ .span = span, .kind = .{ .call = .{ .callee = callee, .type_args = self.typed.callArgs(eid), .args = try self.mod.arena.allocator().dupe(ir.Operand, args), .dest = ir.Place.local(dest), .dest_origin = self.locals.items[dest.index()].origin_var } } });
        return dest;
    }

    fn lowerUnbox(self: *FnLowerer, arg: ast_mod.ExprId, ty: MonoTypeId, implicit: bool, span: Span) anyerror!ir.Operand {
        const p = try self.lowerPlaceOrStage(arg);
        const src = if (p.root == .local and p.projs.len == 0) p.root.local else try self.stageVal(.{ .move = p }, self.typed.expr_types[arg.index()], true, span);
        const dest = try self.allocTemp(ty, span);
        try self.emit(.{ .span = span, .kind = .{ .box_unbox = .{ .src = src, .dest = dest, .implicit = implicit } } });
        return self.operandForPlace(ir.Place.local(dest), ty);
    }

    fn lowerCall(self: *FnLowerer, eid: ast_mod.ExprId, c: anytype, ty: MonoTypeId, span: Span) anyerror!ir.Operand {
        const res = self.resolved.expr_res[c.callee.index()];
        if (res == .builtin) switch (res.builtin) {
            .box_new_fn => {
                const dest = try self.allocTemp(ty, span);
                try self.emitAssign(ir.Place.local(dest), .{ .box_new = .{ .inner = if (c.args.len > 0) try self.lowerExpr(c.args[0]) else .{ .constant = .unit } } }, .none, span);
                return .{ .move = ir.Place.local(dest) };
            },
            .unbox_fn => if (c.args.len == 1) return self.lowerUnbox(c.args[0], ty, false, span),
            .widen_fn, .narrow_fn, .wrap_fn => if (c.args.len == 1) {
                const arg = try self.lowerExpr(c.args[0]);
                const aty = self.typed.expr_types[c.args[0].index()];
                const src: ir.Operand = .{ .copy = ir.Place.local(try self.stageVal(arg, aty, false, span)) };
                const ik: ir.IntrinsicKind = switch (res.builtin) {
                    .widen_fn => .int_widen,
                    .narrow_fn => .int_narrow,
                    else => .int_wrap,
                };
                return .{ .move = ir.Place.local(try self.emitCallStmt(eid, .{ .intrinsic = ik }, &.{src}, ty, span)) };
            },
            // `bytes(s)`: the same pointer, read as `&[u8]`; a plain use, so the view's origin carries over.
            .bytes_fn => if (c.args.len == 1) return .{ .copy = ir.Place.local(try self.stageVal(try self.lowerExpr(c.args[0]), ty, true, span)) },
            .panic_fn => {
                for (c.args) |a| _ = try self.lowerExpr(a);
                _ = try self.emitCallStmt(eid, .{ .intrinsic = .panic_abort }, &.{}, .unit, span);
                self.terminate(.{ .span = span, .kind = .abort });
                return .{ .constant = .unit };
            },
            else => {},
        };
        // A constructor (`Point(1, 2)`, `S(x)`, `Some(x)`, `Ok(x)`) builds its value.
        const ctor: ?u16 = self.variantOf(res) orelse if (res == .def and self.typed.def_to_fn.get(res.def) == null) @intCast(self.resolved.getDef(res.def).sub_index) else null;
        if (ctor) |vi| {
            const fields = try self.gpa.alloc(ir.Operand, c.args.len);
            defer self.gpa.free(fields);
            for (c.args, 0..) |a, i| {
                if (self.ast.exprs.items[a.index()].argument_label) |name| {
                    fields[self.findFieldIndex(ty, self.variantOf(res), name)] = try self.snapshotScalar(a);
                } else fields[i] = try self.lowerExpr(a);
            }
            return self.emitAggregate(ty, .none, vi, fields, self.typed.type_arena.isViewKind(ty), false, span);
        }
        var callee: ir.CallCallee = .{ .intrinsic = .panic_abort };
        var env_arg: ?ir.Operand = null;
        const named_fn: ?types.FnId = if (res == .def) self.typed.def_to_fn.get(res.def) else null;
        if (named_fn) |fid| {
            callee = .{ .direct = fid };
            try self.addCallEdge(fid);
        } else {
            const vc = try self.valueCallee(c.callee, span);
            callee = vc.callee;
            env_arg = vc.env;
        }
        return self.lowerCallArgs(eid, callee, env_arg, c.args, ty, span, false);
    }

    fn tailArg(self: *FnLowerer, a: ast_mod.ExprId, span: Span) !ir.Operand {
        const raw = try self.lowerExpr(a);
        const p = raw.place() orelse return raw;
        if (p.root == .local and p.projs.len == 0) {
            const l = self.locals.items[p.root.local.index()];
            if (l.is_param and l.pass_mode != .owned) return raw;
        }
        const staged = try self.stageVal(raw, self.valueType(a), true, span);
        if (p.root == .local and p.projs.len == 0)
            self.locals.items[staged.index()].out_target = self.locals.items[p.root.local.index()].out_target;
        return self.operandForPlace(ir.Place.local(staged), self.valueType(a));
    }

    fn lowerCallArgs(self: *FnLowerer, eid: ast_mod.ExprId, callee: ir.CallCallee, env_arg: ?ir.Operand, args: []const ast_mod.ExprId, ty: MonoTypeId, span: Span, tail: bool) anyerror!ir.Operand {
        const named = callee == .direct and callee.direct.index() < self.typed.fns.items.len;
        const target = self.typed.method_targets.get(eid);
        const offset: usize = @intFromBool(env_arg != null or target != null);
        const all_ops = try self.gpa.alloc(ir.Operand, args.len + offset);
        defer self.gpa.free(all_ops);
        if (env_arg) |e| all_ops[0] = e;
        var reserved: ?ir.NirLocalId = null;
        if (target) |t| {
            const recv = self.ast.exprs.items[eid.index()].kind.method_call.receiver;
            const borrow = self.typed.receiver_borrows.get(eid);
            if (borrow == null and t.derefs == 0) {
                all_ops[0] = if (tail) try self.tailArg(recv, span) else try self.lowerArg(recv);
            } else {
                var place = try self.lowerPlaceOrStage(recv);
                var layer = self.typed.expr_types[recv.index()];
                for (0..t.derefs) |_| {
                    place = try self.appendProj(place, .deref);
                    layer = self.typed.type_arena.autoDerefInner(layer).?;
                }
                if (borrow) |ref_ty| {
                    if (self.typed.type_arena.passModeOf(ref_ty) == .mut_view) {
                        reserved = try self.emitViewBorrowTemp(place, .exclusive, true, ref_ty, span);
                        all_ops[0] = .{ .move = ir.Place.local(reserved.?) };
                    } else all_ops[0] = try self.lowerBorrow(place, ref_ty, .shared, span);
                } else all_ops[0] = .{ .copy = ir.Place.local(try self.stageVal(.{ .copy = place }, layer, true, span)) };
            }
        }
        const arg_ops = all_ops[offset..];
        for (args, arg_ops, offset..) |a, *op, i| {
            if (tail) {
                op.* = try self.tailArg(a, span);
                continue;
            }
            const arg = self.ast.exprs.items[a.index()];
            const arg_ty = self.typed.expr_types[a.index()];
            if (named and arg.kind == .path and i < self.typed.getFn(callee.direct).param_types.len and self.typed.type_arena.passModeOf(arg_ty) == .mut_view and self.typed.type_arena.passModeOf(self.typed.getFn(callee.direct).param_types[i]) == .mut_view) {
                if (try self.lowerPlace(a)) |p| {
                    op.* = try self.lowerBorrow(try self.appendProj(p, .deref), arg_ty, .exclusive, arg.span);
                    continue;
                }
            }
            op.* = try self.lowerArg(a);
        }
        if (reserved) |btmp| try self.emit(.{ .span = span, .kind = .{ .activate_two_phase = btmp } });
        if (tail) {
            // Only after every argument succeeds can owned values leave the frame's cleanup scope.
            for (all_ops) |arg| if (arg.place()) |p| {
                if (self.ownsTemp(p.root.local)) self.releaseTemp(p.root.local);
            };
            try self.emitAllScopesExit(span);
            self.terminate(.{ .span = span, .kind = .{ .tail_call = .{ .callee = callee, .type_args = self.typed.callArgs(eid), .args = try self.mod.arena.allocator().dupe(ir.Operand, all_ops) } } });
            return .{ .constant = .unit };
        }
        const dest = try self.emitCallStmt(eid, callee, all_ops, ty, span);
        if (reserved) |btmp| if (self.typed.type_arena.propsOf(ty).escape) try self.emit(.{ .span = span, .kind = .{ .scope_end = btmp } });
        if (named and self.typed.type_arena.propsOf(ty).escape) {
            for (self.typed.getFn(callee.direct).param_types) |param| {
                const pt = self.typed.type_arena.getMono(param);
                if (pt == .ref_ty and !self.typed.type_arena.propsOf(pt.ref_ty.inner).escape) break;
            } else for (args, arg_ops) |arg, op| {
                const ak = self.ast.exprs.items[arg.index()].kind;
                if (ak != .unary or (ak.unary.op != .ref_shared and ak.unary.op != .ref_mut and ak.unary.op != .ref_out)) continue;
                if (op.place()) |p| if (p.root == .local and p.projs.len == 0) try self.emit(.{ .span = span, .kind = .{ .scope_end = p.root.local } });
            }
        }
        return self.operandForPlace(ir.Place.local(dest), ty);
    }

    fn lowerAssociated(self: *FnLowerer, eid: ast_mod.ExprId, args: []const ast_mod.ExprId, ty: MonoTypeId, span: Span, tail: bool) !ir.Operand {
        const fid = self.typed.def_to_fn.get(self.resolved.expr_res[eid.index()].def).?;
        try self.addCallEdge(fid);
        return self.lowerCallArgs(eid, .{ .direct = fid }, null, args, ty, span, tail);
    }

    fn lowerMethodCall(self: *FnLowerer, eid: ast_mod.ExprId, mc: anytype, ty: MonoTypeId, span: Span) anyerror!ir.Operand {
        if (self.resolved.expr_res[eid.index()] == .def) return self.lowerAssociated(eid, mc.args, ty, span, false);
        const mname = self.interner.resolve(mc.method);
        // The name-based intrinsics apply only when sema resolved no user method for this call.
        const target = self.typed.method_targets.get(eid);
        const m_len = target == null and std.mem.eql(u8, mname, "len");
        if (m_len) {
            const p = (try self.autoDerefs(mc.receiver)).place;
            const dest = try self.allocTemp(MonoTypeId.usize_ty, span);
            try self.emitAssign(ir.Place.local(dest), .{ .len_of = p }, .none, span);
            return .{ .copy = ir.Place.local(dest) };
        }
        try self.addCallEdge(target.?.id);
        return self.lowerCallArgs(eid, .{ .direct = target.?.id }, null, mc.args, ty, span, false);
    }

    fn addFieldPath(self: *FnLowerer, p: ir.Place) !void {
        for (self.field_paths.items) |k| if (k.eql(p)) return;
        try self.field_paths.append(self.gpa, p);
    }

    /// Type of component `i` of `ty` destructured as a tuple or struct (`variant` null) or as that enum variant.
    /// Only a bare type-parameter field is substituted; a nested generic field keeps its raw
    /// parameters. Binders take sema's local types, so this only steers how unbound components are treated.
    fn compTy(self: *const FnLowerer, ty: ?MonoTypeId, variant: ?u16, i: usize) ?MonoTypeId {
        const arena = &self.typed.type_arena;
        var cur = ty orelse return null;
        if (arena.getMono(cur) == .ref_ty) cur = arena.getMono(cur).ref_ty.inner;
        switch (arena.getMono(cur)) {
            .tuple => |es| return if (i < es.len) es[i] else null,
            .named => |n| {
                const td = arena.getTypeDef(n.def);
                const flds = if (variant) |v| (if (v < td.variants.len) td.variants[v].fields else return null) else td.fields;
                if (i >= flds.len) return null;
                const fm = arena.getMono(flds[i].ty);
                return if (fm == .type_param and fm.type_param.index < n.args.len) n.args[fm.type_param.index] else flds[i].ty;
            },
            else => return null,
        }
    }

    /// Does matching `pid` against a value of type `ty` leave a possibly-linear component unbound?
    /// Nested struct and variant patterns stage their own value and answer for themselves.
    /// Does matching `pid` leave an owned component behind in the scrutinee (a `_` over a Box)?
    /// Then the staged scrutinee has to leave scope, which drops or demands it.
    fn patOwes(self: *const FnLowerer, pid: ast_mod.PatternId, ty: ?MonoTypeId) bool {
        switch (self.ast.patterns.items[pid.index()].kind) {
            .wildcard, .path => return if (ty) |t| !self.typed.type_arena.isCopy(t) else true,
            .tuple => |elems| {
                for (elems, 0..) |e, i| if (self.patOwes(e, self.compTy(ty, null, i))) return true;
                return false;
            },
            else => return false,
        }
    }

    /// A scrutinee read through a view is matched in place: the pattern consumes nothing, and a
    /// binder that would move a component out is judged as a move through that view.
    fn behindView(self: *const FnLowerer, p: ir.Place) bool {
        return p.root == .local and p.projs.len > 0 and p.projs[0] == .deref and self.locals.items[p.root.local.index()].is_view;
    }

    const PatBase = struct { place: ?ir.Place = null, staged: ?ir.NirLocalId = null };

    /// Where a destructuring pattern reads its components from. Through a view the scrutinee stays
    /// put; an owned non-Copy scrutinee is moved into a temp, so destructuring consumes it and
    /// whatever the pattern leaves unbound is still owed there.
    /// Some binder in the pattern moves a non-Copy component out.
    fn patMovesOwned(self: *const FnLowerer, pid: ast_mod.PatternId) bool {
        const res = self.resolved.pat_res[pid.index()];
        return switch (self.ast.patterns.items[pid.index()].kind) {
            .ident => res == .local and !self.typed.type_arena.isCopy(self.typed.local_types[res.local.index()]),
            .tuple => |es| for (es) |e| (if (self.patMovesOwned(e)) break true) else false,
            .variant_tuple => |vt| for (vt.elems) |e| (if (self.patMovesOwned(e)) break true) else false,
            // A shorthand field binder is counted as a move (its type is not looked up here).
            .struct_pat => |sp| for (sp.fields) |f| {
                const sub = f.pattern orelse break true;
                if (self.patMovesOwned(sub)) break true;
            } else false,
            else => false,
        };
    }

    /// Continues in a new block when `discr` is one of `vals`, else jumps to `fail`.
    fn emitSwitch(self: *FnLowerer, discr: ir.Operand, discr_ty: MonoTypeId, vals: []const u64, fail: u32, span: Span) !void {
        const matched = try self.newBlock();
        const targets = try self.mod.arena.allocator().alloc(ir.BlockId, vals.len);
        @memset(targets, @fromBackingInt(@intCast(matched)));
        self.terminate(.{ .span = span, .kind = .{ .switch_int = .{ .discr = discr, .discr_ty = discr_ty, .values = vals, .targets = targets, .otherwise = @fromBackingInt(@intCast(fail)) } } });
        self.cur_block = matched;
    }

    /// The variant a constructor path or pattern names: a user variant, or a builtin `None`/`Some`/`Ok`/`Err`.
    fn variantOf(self: *const FnLowerer, r: resolve.Res) ?u16 {
        return switch (r) {
            .def => |d| if (self.resolved.getDef(d).kind == .variant_def) @intCast(self.resolved.getDef(d).sub_index) else null,
            .builtin => |bk| switch (bk) {
                .none_ctor, .ok_ctor => 0,
                .some_ctor, .err_ctor => 1,
                else => null,
            },
            else => null,
        };
    }

    /// The discriminant values a pattern head accepts, or null when it matches anything there.
    fn headValues(self: *FnLowerer, pid: ast_mod.PatternId) !?[]const u64 {
        const arena = self.mod.arena.allocator();
        const alts: []const ast_mod.PatternId = switch (self.ast.patterns.items[pid.index()].kind) {
            .alternatives => |a| a,
            else => &.{pid},
        };
        var vals: std.ArrayList(u64) = .empty;
        for (alts) |ap| {
            const r = self.resolved.pat_res[ap.index()];
            const v: ?u64 = switch (self.ast.patterns.items[ap.index()].kind) {
                .int_lit => |n| n,
                .bool_lit => |b| @intFromBool(b),
                .literal => |le| switch (self.ast.exprs.items[le.index()].kind) {
                    .char_lit => |ch| ch,
                    else => null,
                },
                else => if (self.variantOf(r)) |x| x else null,
            };
            // `5 | 5` names one value; a switch may list each case only once.
            if (std.mem.indexOfScalar(u64, vals.items, v orelse return null) == null) try vals.append(arena, v.?);
        }
        return vals.items;
    }

    /// Emits a test for every refutable component of `pid` (matched at `place` of type `ty`); any
    /// failing test jumps to `fail`.
    fn emitSubTests(self: *FnLowerer, pid: ast_mod.PatternId, place: ir.Place, ty: MonoTypeId, fail: u32, span: Span) anyerror!void {
        const res = self.resolved.pat_res[pid.index()];
        const variant: ?u16 = self.variantOf(res);
        switch (self.ast.patterns.items[pid.index()].kind) {
            .tuple => |es| for (es, 0..) |e, i| try self.testComponent(e, place, ty, null, i, fail, span),
            .variant_tuple => |vt| for (vt.elems, 0..) |e, i| try self.testComponent(e, place, ty, variant, i, fail, span),
            .struct_pat => |sp| for (sp.fields) |f| if (f.pattern) |sub| try self.testComponent(sub, place, ty, variant, self.findFieldIndex(ty, variant, f.name), fail, span),
            else => {},
        }
    }

    fn testComponent(self: *FnLowerer, sub: ast_mod.PatternId, place: ir.Place, ty: MonoTypeId, variant: ?u16, i: usize, fail: u32, span: Span) anyerror!void {
        const ta = &self.typed.type_arena;
        const cty = self.compTy(ty, variant, i) orelse return;
        const parent = if (ta.getMono(ty) == .ref_ty) try self.appendProj(place, .deref) else place;
        const cp = try self.appendProj(parent, .{ .field = .{ .index = @intCast(i), .variant = variant orelse 0 } });
        if (try self.headValues(sub)) |vals| {
            const is_ref = ta.getMono(cty) == .ref_ty;
            const dp = if (is_ref) try self.appendProj(cp, .deref) else cp;
            try self.emitSwitch(.{ .copy = dp }, if (is_ref) ta.getMono(cty).ref_ty.inner else cty, vals, fail, span);
        }
        try self.emitSubTests(sub, cp, cty, fail, span);
    }

    /// A pattern with a `&x`/`&mut x` binder views its scrutinee in place (rule 11 forbids
    /// mixing those with move binders), so the scrutinee is not moved into a temporary.
    fn patBorrows(self: *const FnLowerer, pid: ast_mod.PatternId) bool {
        return switch (self.ast.patterns.items[pid.index()].kind) {
            .borrow => true,
            .tuple => |es| for (es) |e| (if (self.patBorrows(e)) break true) else false,
            .variant_tuple => |vt| for (vt.elems) |e| (if (self.patBorrows(e)) break true) else false,
            .struct_pat => |sp| for (sp.fields) |f| (if (f.pattern) |sub| if (self.patBorrows(sub)) break true) else false,
            else => false,
        };
    }

    fn patternBase(self: *FnLowerer, pid: ast_mod.PatternId, init_op: ?ir.Operand, ty: ?MonoTypeId, peek: bool, span: Span) !PatBase {
        const op = init_op orelse return .{};
        const p = op.place() orelse return .{};
        const t = ty orelse return .{ .place = p };
        if (self.typed.type_arena.getMono(t) == .ref_ty) return .{ .place = try self.appendProj(p, .deref) };
        if (peek or op == .copy or self.behindView(p) or self.patBorrows(pid)) return .{ .place = p };
        const tmp = try self.stageVal(op, t, false, span);
        return .{ .place = ir.Place.local(tmp), .staged = tmp };
    }

    fn compOp(self: *const FnLowerer, parent: ir.Operand, p: ir.Place, cty: ?MonoTypeId) ir.Operand {
        return if (cty) |t| self.operandForPlace(p, t) else if (parent == .copy) .{ .copy = p } else .{ .move = p };
    }

    /// `peek` binds read-only copies that own nothing (match guards run before the arm commits).
    fn bindLocal(self: *FnLowerer, rlid: resolve.LocalId, name: SymbolId, is_mut: bool, init_op: ?ir.Operand, peek: bool, local_span: Span, bind_span: Span) !void {
        const lty = self.typed.local_types[rlid.index()];
        const nlid = try self.addLocal(name, lty, false, 0, is_mut, local_span);
        try self.resolve_to_nir.put(self.gpa, rlid, nlid);
        self.locals.items[nlid.index()].guard_binder = peek;
        try self.trackInScope(nlid);
        const op = init_op orelse return;
        try self.emitAssignLocal(nlid, .{ .use = if (op.place()) |p| (if (peek) ir.Operand{ .copy = p } else self.operandForPlace(p, lty)) else op }, bind_span);
    }

    fn lowerPatternBind(self: *FnLowerer, pid: ast_mod.PatternId, init_op: ?ir.Operand, ty: ?MonoTypeId, peek: bool, span: Span) anyerror!void {
        const pat = self.ast.patterns.items[pid.index()];
        const res = self.resolved.pat_res[pid.index()];
        switch (pat.kind) {
            .literal, .alternatives => {},
            .borrow => |b| if (res == .local) {
                const lty = self.typed.local_types[res.local.index()];
                const bp = (init_op orelse return).place() orelse return;
                const op = try self.lowerBorrow(bp, lty, if (b.exclusive) .exclusive else .shared, span);
                try self.bindLocal(res.local, b.name, false, op, peek, pat.span, span);
            },
            .wildcard, .int_lit, .bool_lit => {},
            // Matching a payload-free constructor of a linear type discharges it: nothing in it can
            // still be owed. Other scrutinees are only inspected (rule 11: no move binder, no move).
            .path => if (!peek and res == .def and init_op != null and init_op.? == .move and !self.behindView(init_op.?.move)) if (ty) |t| {
                if (self.typed.type_arena.getMono(t) != .ref_ty and self.typed.type_arena.isLinear(t)) _ = try self.stageVal(init_op.?, t, false, span);
            },
            .ident => |id| if (res == .local) try self.bindLocal(res.local, id.name, id.is_mut, init_op, peek, pat.span, span),
            .tuple => |elems| {
                const parent = init_op orelse return;
                const bp = parent.place() orelse return;
                for (elems, 0..) |e, i| {
                    const cty = self.compTy(ty, null, i);
                    try self.lowerPatternBind(e, self.compOp(parent, try self.appendProj(bp, .{ .field = .{ .index = @intCast(i) } }), cty), cty, peek, span);
                }
            },
            .variant_tuple => |vt| {
                const variant: ?u16 = self.variantOf(res);
                const pb = try self.patternBase(pid, init_op, ty, peek, span);
                var owes = false;
                for (vt.elems, 0..) |e, i| {
                    const cty = self.compTy(ty, variant, i);
                    owes = owes or self.patOwes(e, cty);
                    const bp = pb.place orelse continue;
                    const cp = try self.appendProj(bp, .{ .field = .{ .index = @intCast(i), .variant = variant orelse 0 } });
                    if (pb.staged != null) try self.addFieldPath(cp);
                    try self.lowerPatternBind(e, self.compOp(init_op.?, cp, cty), cty, peek, span);
                }
                if (pb.staged) |tmp| if (owes or self.locals.items[tmp.index()].usage == .affine) try self.trackInScope(tmp);
            },
            .struct_pat => |sp| {
                const variant = self.variantOf(res);
                const pb = try self.patternBase(pid, init_op, ty, peek, span);
                var owes = false;
                if (ty) |t| {
                    const arena = &self.typed.type_arena;
                    const inner = if (arena.getMono(t) == .ref_ty) arena.getMono(t).ref_ty.inner else t;
                    if (arena.getMono(inner) == .named) {
                        const td = arena.getTypeDef(arena.getMono(inner).named.def);
                        for (if (variant) |v| td.variants[v].fields else td.fields, 0..) |fd, fi| {
                            for (sp.fields) |f| if (f.name == fd.name) break else {} else owes = owes or arena.isLinear(self.compTy(ty, variant, fi) orelse fd.ty);
                        }
                    }
                } else owes = true;
                for (sp.fields) |f| {
                    const idx = if (ty) |t| self.findFieldIndex(t, variant, f.name) else 0;
                    const cty = self.compTy(ty, variant, idx);
                    const fop: ?ir.Operand = if (pb.place) |bp| blk: {
                        const cp = try self.appendProj(bp, .{ .field = .{ .index = idx, .variant = variant orelse 0 } });
                        if (pb.staged != null) try self.addFieldPath(cp);
                        break :blk self.compOp(init_op.?, cp, cty);
                    } else null;
                    if (f.pattern) |sub| {
                        owes = owes or self.patOwes(sub, cty);
                        try self.lowerPatternBind(sub, fop, cty, peek, span);
                    } else if (self.resolved.fn_locals.get(self.fn_info.def_id)) |locals| for (locals) |rlid| {
                        const li = self.resolved.getLocal(rlid);
                        if (li.name == f.name and li.span.start == f.span.start) try self.bindLocal(rlid, f.name, false, fop, peek, f.span, span);
                    };
                }
                if (pb.staged) |tmp| if (owes or self.locals.items[tmp.index()].usage == .affine) try self.trackInScope(tmp);
            },
        }
    }
};

fn forTermTargets(term: *ir.Terminator, ctx: anytype, comptime cb: anytype) !void {
    switch (term.kind) {
        .goto => |*t| try cb(ctx, t),
        .branch => |*br| {
            try cb(ctx, &br.then_bb);
            try cb(ctx, &br.else_bb);
        },
        .switch_int => |*sw| {
            for (sw.targets) |*t| try cb(ctx, t);
            try cb(ctx, &sw.otherwise);
        },
        else => {},
    }
}

/// `closure`: `fn_info` describes that closure's body, whose parameter 0 is its environment when it captures.
fn lowerFn(gpa: std.mem.Allocator, ast: *const Ast, resolved: *const ResolvedModule, typed: *const TypedModule, interner: *const base.Interner, mod: *ir.NirModule, fn_info: sema.TypedFnInfo, closure: ?ast_mod.ExprId, call_edges: *std.ArrayList(Csr(u32).Edge)) !ir.NirFn {
    var out: ir.NirFn = .{
        .id = fn_info.id,
        .name = fn_info.name,
        .span = fn_info.span,
        .is_pub = fn_info.is_pub or fn_info.is_instance_method,
        .is_extern = fn_info.is_extern,
        .has_body = fn_info.body != null,
        .generic_param_count = @intCast(fn_info.generic_params.len),
        .param_count = @intCast(fn_info.param_types.len),
        .ret_type = fn_info.ret_type,
        .ret_is_view = typed.type_arena.isViewKind(fn_info.ret_type),
        .declared_bounds = fn_info.declared_bounds,
    };
    var l = FnLowerer{ .gpa = gpa, .ast = ast, .resolved = resolved, .typed = typed, .interner = interner, .mod = mod, .fn_info = fn_info, .call_edges = call_edges };
    defer l.deinit();

    var first: usize = 0;
    if (closure) |eid| {
        const cid = typed.expr_closure.get(eid).?;
        const ci = typed.type_arena.getClosure(cid);
        out.is_closure_body = true;
        if (ci.env_type != .unit) {
            out.env = switch (ci.kind) {
                .fn_shared => .shared,
                .fn_mut => .exclusive,
                .fn_once => .owned,
            };
            const env = try l.addLocal(.empty, ci.env_type, true, 0, false, fn_info.span);
            first = 1;
            out.in_bound = ci.in_bound;
            const views = try mod.arena.allocator().alloc(bool, ci.modes.len);
            for (ci.modes, views) |m, *v| v.* = m == .by_ref or m == .by_mut;
            out.env_views = views;
            // A capture is field `i` of the environment, behind the environment view unless the body owns it;
            // a capture held by view is reached through that view.
            const entries = typed.closure_captures.get(cid) orelse &.{};
            const names = try mod.arena.allocator().alloc(SymbolId, entries.len);
            out.env_names = names;
            for (entries, 0..) |ce, i| {
                names[i] = resolved.getLocal(ce.local).name;
                var projs: std.ArrayList(ir.Projection) = .empty;
                defer projs.deinit(gpa);
                if (out.env != .owned) try projs.append(gpa, .deref);
                try projs.append(gpa, .{ .field = .{ .index = @intCast(i) } });
                if (ce.mode == .by_ref or ce.mode == .by_mut) try projs.append(gpa, .deref);
                const place = try l.dupPlace(.{ .local = env }, projs.items);
                try l.captures.put(gpa, ce.local, place);
                // Name an owed capture even when the body never moves any field.
                if (ce.mode == .by_value and typed.type_arena.isLinear(ce.ty)) try l.addFieldPath(place);
            }
        }
    }
    for (fn_info.param_locals, 0..) |rlid, i| {
        const li = resolved.getLocal(rlid);
        const pi = i + first;
        try l.resolve_to_nir.put(gpa, rlid, try l.addLocal(li.name, if (pi < fn_info.param_types.len) fn_info.param_types[pi] else MonoTypeId.unit, true, @intCast(pi), li.is_mut, li.span));
    }
    if (closure) |eid| for (ast.exprs.items[eid.index()].kind.closure.params, first..) |cp, pi| {
        const pat = ast.patterns.items[cp.pattern.index()];
        const lid = try l.addLocal(.empty, fn_info.param_types[pi], true, @intCast(pi), true, pat.span);
        if (pat.kind == .ident) {
            l.locals.items[lid.index()].name = pat.kind.ident.name;
            l.locals.items[lid.index()].is_mut = pat.kind.ident.is_mut;
            try l.resolve_to_nir.put(gpa, resolved.pat_res[cp.pattern.index()].local, lid);
        }
    };
    l.n_params = l.locals.items.len;
    const body_eid = fn_info.body orelse {
        out.locals = try l.locals.toOwnedSlice(gpa);
        out.origin_var_count = l.next_origin;
        return out;
    };

    _ = try l.newBlock();
    try l.pushScope();
    if (closure) |eid| for (ast.exprs.items[eid.index()].kind.closure.params, first..) |cp, pi| {
        const pat = ast.patterns.items[cp.pattern.index()];
        if (pat.kind == .ident) continue;
        const ty = fn_info.param_types[pi];
        try l.lowerPatternBind(cp.pattern, l.operandForPlace(ir.Place.local(ir.NirLocalId.from(pi)), ty), ty, false, pat.span);
    };
    const res_op = try l.lowerExpr(body_eid);
    if (l.blocks.items[l.cur_block].terminator == null) {
        _ = try l.emitReturn(res_op, false, fn_info.span);
    } else while (l.scopes.items.len > 0) {
        var f = l.scopes.pop().?;
        f.locals.deinit(gpa);
    }

    var raw_edges: std.ArrayList(Csr(u32).Edge) = .empty;
    defer raw_edges.deinit(gpa);
    for (l.blocks.items, 0..) |blk, bi| {
        // Collect borrows before splitting reassignment origins, regardless of statement order.
        for (blk.stmts.items) |st| if (st.kind == .assign and st.kind.assign.rvalue == .borrow) {
            const place = st.kind.assign.rvalue.borrow.place;
            if (place.root != .local) continue;
            const root = &l.locals.items[place.root.local.index()];
            const arena = &l.typed.type_arena;
            var cur = ir.ResolvedPlace{ .ty = root.ty };
            for (place.projs) |pr| {
                if (pr == .deref and arena.getMono(cur.ty) == .ref_ty) break;
                cur = ir.stepProjection(arena, cur, pr) orelse {
                    root.address_taken = true;
                    break;
                };
            } else root.address_taken = true;
        };
        var t = blk.terminator orelse ir.Terminator{ .kind = .abort };
        const Ctx = struct {
            g: std.mem.Allocator,
            e: *std.ArrayList(Csr(u32).Edge),
            from: u32,
            fn add(c: @This(), target: *ir.BlockId) !void {
                try c.e.append(c.g, .{ .from = c.from, .to = @backingInt(target.*) });
            }
        };
        try forTermTargets(&t, Ctx{ .g = gpa, .e = &raw_edges, .from = @intCast(bi) }, Ctx.add);
    }
    var raw_succ = try Csr(u32).buildFromEdges(gpa, l.blocks.items.len, raw_edges.items);
    defer raw_succ.deinit(gpa);
    var rpo = try base.computeRpo(gpa, 0, raw_succ);
    defer rpo.deinit(gpa);

    const final_blocks = try gpa.alloc(ir.BasicBlock, rpo.rpo_order.len);
    var built_blocks: usize = 0;
    errdefer {
        for (final_blocks[0..built_blocks]) |b| if (b.stmts.len > 0) gpa.free(b.stmts);
        gpa.free(final_blocks);
    }
    var succ_e: std.ArrayList(Csr(u32).Edge) = .empty;
    defer succ_e.deinit(gpa);
    var pred_e: std.ArrayList(Csr(u32).Edge) = .empty;
    defer pred_e.deinit(gpa);
    var next_pt: u32 = 0;

    for (rpo.rpo_order, 0..) |old_bb, ni| {
        const stmts = try gpa.dupe(ir.Stmt, l.blocks.items[old_bb].stmts.items);
        errdefer if (stmts.len > 0) gpa.free(stmts);
        for (stmts) |*s| {
            if (s.kind == .assign) {
                const a = &s.kind.assign;
                if (a.ssa_origin == .none and a.rvalue == .use and a.dest.root == .local and a.dest.projs.len == 0) {
                    const local = l.locals.items[a.dest.root.local.index()];
                    if (local.is_view) a.ssa_origin = if (local.address_taken) local.origin_var else l.allocOrigin();
                }
            }
            s.point = next_pt;
            next_pt += 1;
        }
        var term = l.blocks.items[old_bb].terminator orelse ir.Terminator{ .kind = .abort };
        term.point = next_pt;
        next_pt += 1;
        if (term.kind == .switch_int) term.kind.switch_int.targets = try mod.arena.allocator().dupe(ir.BlockId, term.kind.switch_int.targets);
        const RCtx = struct {
            g: std.mem.Allocator,
            map: []const ?u32,
            se: *std.ArrayList(Csr(u32).Edge),
            pe: *std.ArrayList(Csr(u32).Edge),
            from: u32,
            fn go(c: @This(), target: *ir.BlockId) !void {
                const nt = c.map[@backingInt(target.*)].?;
                target.* = @fromBackingInt(@intCast(nt));
                try c.se.append(c.g, .{ .from = c.from, .to = nt });
                try c.pe.append(c.g, .{ .from = nt, .to = c.from });
            }
        };
        try forTermTargets(&term, RCtx{ .g = gpa, .map = rpo.old_to_rpo, .se = &succ_e, .pe = &pred_e, .from = @intCast(ni) }, RCtx.go);
        final_blocks[ni] = .{ .id = @fromBackingInt(@intCast(@as(u32, @intCast(ni)))), .stmts = stmts, .terminator = term };
        built_blocks = ni + 1;
    }
    out.locals = try l.locals.toOwnedSlice(gpa);
    out.field_paths = try mod.arena.allocator().dupe(ir.Place, l.field_paths.items);
    out.blocks = final_blocks;
    out.succ_csr = try Csr(u32).buildFromEdges(gpa, rpo.rpo_order.len, succ_e.items);
    out.pred_csr = try Csr(u32).buildFromEdges(gpa, rpo.rpo_order.len, pred_e.items);
    out.origin_var_count = l.next_origin;
    out.point_count = next_pt;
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
