const std = @import("std");
const base = @import("mutual_base");
const types = @import("mutual_types");
const nir = @import("mutual_nir");

const BitSet = base.BitSet;
const DenseBitMatrix = base.DenseBitMatrix;
const FnSummary = types.FnSummary;

pub const DropStrategy = enum(u8) { noop, static_drop, drop_flag };
pub const DropDecision = struct { point: nir.StmtPoint, local: nir.NirLocalId, strategy: DropStrategy };

pub const InitResult = struct {
    must_in: DenseBitMatrix,
    may_in: DenseBitMatrix,
    ret_init_is_top: bool,
    ret_must_init: BitSet,
    drop_decisions: std.ArrayList(DropDecision) = .empty,
    local_count: usize,
    static_count: usize,

    pub fn deinit(self: *InitResult, gpa: std.mem.Allocator) void {
        self.must_in.deinit(gpa);
        self.may_in.deinit(gpa);
        self.ret_must_init.deinit(gpa);
        self.drop_decisions.deinit(gpa);
    }
};

/// Number of sibling components addressable by `.field` on a value of type `ty` (0 if unknown).
fn fieldCount(arena: *const types.TypeArena, ty: types.MonoTypeId) usize {
    var cur = ty;
    for (0..8) |_| {
        cur = arena.autoDerefInner(cur) orelse return switch (arena.getMono(cur)) {
            .tuple => |es| es.len,
            .closure => |c| arena.getClosure(c.id).field_types.len,
            .named => |n| arena.getTypeDef(n.def).fields.len,
            else => 0,
        };
    }
    return 0;
}

/// Leaf move paths. `scratch` owns the projection slices of sibling paths added here.
fn projectedMoves(gpa: std.mem.Allocator, scratch: std.mem.Allocator, mod: *const nir.NirModule, f: *const nir.NirFn) !std.ArrayList(nir.Place) {
    var paths: std.ArrayList(nir.Place) = .empty;
    errdefer paths.deinit(gpa);
    try paths.appendSlice(gpa, f.field_paths);
    const Ctx = struct {
        gpa: std.mem.Allocator,
        paths: *std.ArrayList(nir.Place),
        fn add(c: @This(), op: nir.Operand) !void {
            if (op != .move or op.move.projs.len == 0) return;
            for (c.paths.items) |p| if (p.eql(op.move)) return;
            try c.paths.append(c.gpa, op.move);
        }
    };
    const ctx = Ctx{ .gpa = gpa, .paths = &paths };
    for (f.blocks) |bb| for (bb.stmts) |stmt| switch (stmt.kind) {
        .assign => |a| try a.rvalue.forOperands(ctx, Ctx.add),
        .call => |c| for (c.args) |op| try Ctx.add(ctx, op),
        else => {},
    };
    // A moved component makes its siblings leaves too: an untouched sibling must keep the
    // aggregate (partly) initialised instead of vanishing with the derived root bit.
    if (mod.type_arena) |arena| {
        var pi: usize = 0;
        while (pi < paths.items.len) : (pi += 1) {
            const mp = paths.items[pi];
            for (mp.projs, 0..) |pr, depth| {
                if (pr != .field) continue;
                const rp = mod.resolvePlace(arena, f, .{ .root = mp.root, .projs = mp.projs[0..depth] }) orelse continue;
                for (0..fieldCount(arena, rp.ty)) |fi| {
                    const projs = try scratch.dupe(nir.Projection, mp.projs[0 .. depth + 1]);
                    projs[depth] = .{ .field = .{ .index = @intCast(fi) } };
                    const cand = nir.Place{ .root = mp.root, .projs = projs };
                    for (paths.items) |k| if (k.eql(cand)) break else {} else try paths.append(gpa, cand);
                }
            }
        }
    }
    var i: usize = 0;
    while (i < paths.items.len) {
        for (paths.items) |child| if (child.projs.len > paths.items[i].projs.len and child.overlaps(paths.items[i])) {
            _ = paths.swapRemove(i);
            break;
        } else {} else i += 1;
    }
    return paths;
}

pub fn analyzeInit(gpa: std.mem.Allocator, mod: *const nir.NirModule, f: *const nir.NirFn, summaries: []const FnSummary, interner: *const base.Interner, diags: ?*base.DiagnosticBag) !InitResult {
    const lc = f.locals.len;
    const sc = mod.statics.items.len;
    var scratch = std.heap.ArenaAllocator.init(gpa);
    defer scratch.deinit();
    var moves = try projectedMoves(gpa, scratch.allocator(), mod, f);
    defer moves.deinit(gpa);
    const paths = moves.items;
    const pc = lc + sc + paths.len;
    const bc = f.blocks.len;

    var must_in = try DenseBitMatrix.initFull(gpa, bc, pc);
    errdefer must_in.deinit(gpa);
    var may_in = try DenseBitMatrix.initEmpty(gpa, bc, pc);
    errdefer may_in.deinit(gpa);
    var must_out = try DenseBitMatrix.initFull(gpa, bc, pc);
    defer must_out.deinit(gpa);
    var may_out = try DenseBitMatrix.initEmpty(gpa, bc, pc);
    defer may_out.deinit(gpa);
    var ret_must = try BitSet.initFull(gpa, pc);
    errdefer ret_must.deinit(gpa);
    if (bc == 0) return .{ .must_in = must_in, .may_in = may_in, .ret_init_is_top = true, .ret_must_init = ret_must, .local_count = lc, .static_count = sc };

    var em = must_in.rowMut(0);
    em.clearAll();
    var ey = may_in.rowMut(0);
    ey.clearAll();
    for (f.locals, 0..) |l, i| if (l.is_param and l.pass_mode != .out_view) {
        em.set(i);
        ey.set(i);
    };
    for (0..sc) |si| {
        em.set(lc + si);
        ey.set(lc + si);
    }
    // A pointee starts whole whatever the view's own state; only a move through the view opens a hole.
    for (paths, 0..) |p, i| if (isPointeeLeaf(f, p) or em.isSet(rootIdx(p, lc))) {
        em.set(lc + sc + i);
        ey.set(lc + sc + i);
    };

    var cm = try BitSet.initEmpty(gpa, pc);
    defer cm.deinit(gpa);
    var cy = try BitSet.initEmpty(gpa, pc);
    defer cy.deinit(gpa);

    var changed = true;
    while (changed) {
        changed = false;
        for (0..bc) |bi| {
            if (bi > 0 and f.pred_csr.slice(bi).len > 0) {
                var mi = must_in.rowMut(bi);
                mi.setAll();
                var yi = may_in.rowMut(bi);
                yi.clearAll();
                for (f.pred_csr.slice(bi)) |p| {
                    _ = mi.intersectWith(must_out.row(p));
                    _ = yi.unionWith(may_out.row(p));
                }
            }
            cm.copyFrom(must_in.row(bi));
            cy.copyFrom(may_in.row(bi));
            try transferBlock(gpa, paths, mod, f, bi, summaries, &cm, &cy, lc, null, null, null);
            if (!must_out.row(bi).eql(cm) or !may_out.row(bi).eql(cy)) {
                var mo = must_out.rowMut(bi);
                mo.copyFrom(cm);
                var yo = may_out.rowMut(bi);
                yo.copyFrom(cy);
                changed = true;
            }
        }
    }

    var has_ret = false;
    var drops: std.ArrayList(DropDecision) = .empty;
    errdefer drops.deinit(gpa);
    for (0..bc) |bi| {
        cm.copyFrom(must_in.row(bi));
        cy.copyFrom(may_in.row(bi));
        try transferBlock(gpa, paths, mod, f, bi, summaries, &cm, &cy, lc, interner, diags, &drops);
        const term = f.blocks[bi].terminator;
        switch (term.kind) {
            .branch => |br| try checkOp(gpa, paths, mod, f, br.cond, cm, lc, term.span, interner, diags),
            .switch_int => |sw| try checkOp(gpa, paths, mod, f, sw.discr, cm, lc, term.span, interner, diags),
            .tail_call, .return_val => {
                if (term.kind == .tail_call) {
                    const tc = term.kind.tail_call;
                    for (tc.args) |a| {
                        try checkOp(gpa, paths, mod, f, a, cm, lc, term.span, interner, diags);
                        applyMove(paths, lc + sc, f, a, &cm, &cy);
                    }
                    if (calleeOperand(mod, f, tc.callee)) |cop| {
                        try checkOp(gpa, paths, mod, f, cop, cm, lc, term.span, interner, diags);
                        applyMove(paths, lc + sc, f, cop, &cm, &cy);
                    }
                    applyCallOutInit(paths, lc + sc, mod, f, summaries, tc.callee, tc.args, &cm, &cy);
                } else if (term.kind.return_val) |op| try checkOp(gpa, paths, mod, f, op, cm, lc, term.span, interner, diags);
                has_ret = true;
                _ = ret_must.intersectWith(cm);
                if (diags) |db| try checkRetParams(gpa, paths, f, cm, lc, sc, term.span, interner, db);
            },
            else => {},
        }
    }
    return .{ .must_in = must_in, .may_in = may_in, .ret_init_is_top = !has_ret, .ret_must_init = ret_must, .drop_decisions = drops, .local_count = lc, .static_count = sc };
}

fn applyCallOutInit(paths: []const nir.Place, off: usize, mod: *const nir.NirModule, f: *const nir.NirFn, summaries: []const FnSummary, callee: nir.CallCallee, args: []const nir.Operand, cm: *BitSet, cy: *BitSet) void {
    const Ctx = struct {
        fn mark(ps: []const nir.Place, o: usize, fun: *const nir.NirFn, as: []const nir.Operand, out_param: usize, m: *BitSet, y: *BitSet) void {
            if (out_param >= as.len) return;
            const p = as[out_param].place() orelse return;
            const target = if (p.root == .local and p.projs.len == 0) fun.getLocal(p.root.local).out_target orelse p else p;
            updatePlace(ps, o, fun, target, m, y, true);
        }
    };
    if (callee == .value) {
        for (callee.value.param_modes, 0..) |mode, pi| if (mode == .out_view) Ctx.mark(paths, off, f, args, pi, cm, cy);
    }
    if (callee != .direct) return;
    const sum = &summaries[callee.direct.index()];
    // While a recursive callee's `init` is still ⊤ it promises every `&out` parameter.
    if (sum.init_is_top) {
        const cf = mod.getFn(callee.direct);
        for (0..cf.param_count) |pi| if (cf.param(pi).pass_mode == .out_view) Ctx.mark(paths, off, f, args, pi, cm, cy);
    } else for (sum.init.items) |it| Ctx.mark(paths, off, f, args, it.out_param, cm, cy);
}

fn needsRefill(paths: []const nir.Place, off: usize, li: usize, cm: BitSet) bool {
    for (paths, 0..) |p, pi| {
        if (p.root == .local and p.root.local.index() == li and p.projs.len > 0 and p.projs[0] == .deref and !cm.isSet(off + pi)) return true;
    }
    return false;
}

fn checkRetParams(gpa: std.mem.Allocator, paths: []const nir.Place, f: *const nir.NirFn, cm: BitSet, lc: usize, sc: usize, span: base.Span, interner: *const base.Interner, db: *base.DiagnosticBag) !void {
    for (f.locals, 0..) |l, li| {
        if (!l.is_param) continue;
        if (l.pass_mode == .out_view and !cm.isSet(li)) {
            try db.addError(gpa, .out_param_uninit, span, "`&out` parameter `{s}` is not initialized on all return paths", .{interner.resolve(l.name)});
        } else if (l.pass_mode == .mut_view and needsRefill(paths, lc + sc, li, cm)) {
            try db.addError(gpa, .mut_ref_uninit_on_return, span, "`&mut` parameter `{s}` target left uninitialized on return", .{interner.resolve(l.name)});
        }
    }
}

fn rootIdx(p: nir.Place, lc: usize) usize {
    return switch (p.root) {
        .local => |l| l.index(),
        .static_var => |s| lc + s.index(),
    };
}

/// For a `&T` / `&mut T` local the root bit is the view itself; a leaf behind its deref is a hole
/// in the pointee. (`&out` keeps the root bit as "target initialised".)
fn isPointeeLeaf(f: *const nir.NirFn, p: nir.Place) bool {
    if (p.root != .local or p.projs.len == 0 or p.projs[0] != .deref) return false;
    const pm = f.getLocal(p.root.local).pass_mode;
    return pm == .mut_view or pm == .shared_view;
}

/// A move may leave a hole behind a view only directly behind a `&mut` parameter, whose
/// refill is checked on every return. Any other view (`&T`, a local `&mut`, a view held in a
/// field, a view reached through another view) and any indexed element must stay whole.
/// Consuming a whole Box has its own unbox instruction.
fn moveError(mod: *const nir.NirModule, f: *const nir.NirFn, place: nir.Place) ?base.DiagCode {
    const arena = mod.type_arena orelse return null;
    var cur = nir.ir.ResolvedPlace{ .ty = mod.rootType(f, place) };
    var borrowed = false;
    for (place.projs, 0..) |pr, i| {
        if (pr == .index) return if (borrowed) .borrow_conflict else .use_of_moved_value;
        if (pr == .deref) {
            const m = arena.getMono(cur.ty);
            if (m == .named and arena.getTypeDef(m.named.def).builtin == .box_ty) {
                if (i + 1 < place.projs.len) return if (borrowed) .borrow_conflict else .use_of_moved_value;
            } else {
                if (i != 0 or place.root != .local or m != .ref_ty or m.ref_ty.kind != .exclusive) return .borrow_conflict;
                const l = f.getLocal(place.root.local);
                if (!l.is_param or l.pass_mode != .mut_view) return .borrow_conflict;
                borrowed = true;
            }
        }
        cur = nir.ir.stepProjection(arena, cur, pr) orelse return .borrow_conflict;
    }
    return null;
}

fn placeName(f: *const nir.NirFn, place: nir.Place) base.SymbolId {
    if (place.root != .local) return .empty;
    const l = f.getLocal(place.root.local);
    if (l.id.index() == 0 and f.env_names.len != 0) {
        const field: usize = if (f.env == .owned) 0 else 1;
        if (place.projs.len > field and place.projs[field] == .field)
            return f.env_names[place.projs[field].field.index];
    }
    return l.name;
}

fn checkOp(gpa: std.mem.Allocator, paths: []const nir.Place, mod: *const nir.NirModule, f: *const nir.NirFn, op: nir.Operand, cm: BitSet, lc: usize, span: base.Span, interner: ?*const base.Interner, diags: ?*base.DiagnosticBag) !void {
    const place = op.place() orelse return;
    if (op == .move) if (diags) |db| if (moveError(mod, f, place)) |code|
        try db.addError(gpa, code, span, "{s}", .{if (code == .use_of_moved_value) "cannot move an indexed element or part of a Box" else "only a mutable view parameter can be moved out of directly"});
    // A bare `&out` parameter may be forwarded before its target is initialised.
    if (place.root == .local and place.projs.len == 0 and f.getLocal(place.root.local).is_param and f.getLocal(place.root.local).pass_mode == .out_view) return;
    var ok = cm.isSet(rootIdx(place, lc));
    var matched = false;
    var pointee_ok = true;
    for (paths, 0..) |p, i| if (place.overlaps(p)) {
        const set = cm.isSet(lc + mod.statics.items.len + i);
        if (isPointeeLeaf(f, p)) {
            pointee_ok = pointee_ok and set;
            continue;
        }
        if (!matched) ok = true;
        matched = true;
        ok = ok and set;
    };
    if (!(ok and pointee_ok)) if (diags) |db| try reportMoved(gpa, f, place, span, interner, db);
}

fn reportMoved(gpa: std.mem.Allocator, f: *const nir.NirFn, place: nir.Place, span: base.Span, interner: ?*const base.Interner, db: *base.DiagnosticBag) !void {
    const name = placeName(f, place);
    if (name != .empty) try db.addError(gpa, .use_of_moved_value, span, "use of moved or uninitialized value `{s}`", .{interner.?.resolve(name)});
}

fn updatePlace(paths: []const nir.Place, off: usize, f: *const nir.NirFn, p: nir.Place, must: *BitSet, may: *BitSet, init: bool) void {
    const root = rootIdx(p, f.locals.len);
    const through_view = isPointeeLeaf(f, p);
    // An indexed write cannot prove the whole aggregate initialised.
    var proves = init;
    for (p.projs) |pr| if (pr == .index) {
        proves = false;
    };
    var any = false;
    var all_m = true;
    var any_y = false;
    for (paths, 0..) |leaf, i| {
        if (!p.root.eql(leaf.root)) continue;
        // Pointee holes are not the view's own state: moving or rebinding the view leaves them alone.
        if (isPointeeLeaf(f, leaf) != through_view) continue;
        any = true;
        if (p.overlaps(leaf) and p.projs.len <= leaf.projs.len) {
            if (init) {
                if (proves) must.set(off + i);
                may.set(off + i);
            } else {
                must.unset(off + i);
                may.unset(off + i);
            }
        }
        all_m = all_m and must.isSet(off + i);
        any_y = any_y or may.isSet(off + i);
    }
    if (through_view) return;
    if (any) {
        if (all_m) must.set(root) else must.unset(root);
        if (any_y) may.set(root) else may.unset(root);
    } else if (init) {
        if (proves) must.set(root);
        may.set(root);
    } else {
        must.unset(root);
        may.unset(root);
    }
}

fn applyMove(paths: []const nir.Place, off: usize, f: *const nir.NirFn, op: nir.Operand, cm: *BitSet, cy: *BitSet) void {
    if (op != .move) return;
    if (op.move.projs.len == 0 and op.move.root == .local and f.getLocal(op.move.root.local).usage == .copy) return;
    updatePlace(paths, off, f, op.move, cm, cy, false);
}

fn isLinearWithArgs(arena: *const types.TypeArena, ty: types.MonoTypeId, targs: []const types.MonoTypeId) bool {
    return switch (arena.getMono(ty)) {
        .type_param => |tp| if (tp.index < targs.len) arena.isLinear(targs[tp.index]) else tp.allow_linear,
        .tuple => |es| blk: {
            for (es) |e| if (isLinearWithArgs(arena, e, targs)) break :blk true;
            break :blk false;
        },
        .array => |a| isLinearWithArgs(arena, a.elem, targs),
        .slice => |e| isLinearWithArgs(arena, e, targs),
        .named => |n| blk: {
            if (arena.getTypeDef(n.def).is_linear) break :blk true;
            for (n.args) |a| if (isLinearWithArgs(arena, a, targs)) break :blk true;
            break :blk arena.isLinear(ty);
        },
        else => arena.isLinear(ty),
    };
}

fn placeMayInit(paths: []const nir.Place, off: usize, lc: usize, p: nir.Place, cy: BitSet) bool {
    var matched = false;
    var any = false;
    for (paths, 0..) |leaf, i| if (p.overlaps(leaf)) {
        matched = true;
        if (cy.isSet(off + i)) any = true;
    };
    return if (matched) any else cy.isSet(rootIdx(p, lc));
}

/// Is a linear local still owed? With tracked leaves, a may-initialised leaf counts when its own
/// type is linear (or unknown) or when it sits inside a declared-`linear` type, which is only
/// discharged whole. A leftover Copy or affine component of a tuple is not an obligation.
fn linearOwed(paths: []const nir.Place, off: usize, mod: *const nir.NirModule, f: *const nir.NirFn, lid: nir.NirLocalId, cy: BitSet) ?nir.Place {
    var any = false;
    for (paths, 0..) |leaf, i| {
        if (!leaf.root.eql(nir.Place.local(lid).root)) continue;
        any = true;
        if (!cy.isSet(off + i)) continue;
        const arena = mod.type_arena orelse return leaf;
        for (0..leaf.projs.len + 1) |depth| {
            const rp = mod.resolvePlace(arena, f, .{ .root = leaf.root, .projs = leaf.projs[0..depth] }) orelse return leaf;
            const m = arena.getMono(rp.ty);
            if (m == .named and arena.getTypeDef(m.named.def).is_linear) return leaf;
            if (depth == leaf.projs.len and isLinearWithArgs(arena, rp.ty, rp.type_args)) return leaf;
        }
    }
    return if (!any and cy.isSet(lid.index())) nir.Place.local(lid) else null;
}

/// Calling a function value reads it, and calling a `once` one consumes it.
fn calleeOperand(mod: *const nir.NirModule, f: *const nir.NirFn, callee: nir.CallCallee) ?nir.Operand {
    _ = mod;
    _ = f;
    if (callee != .value) return null;
    return if (callee.value.kind == .fn_once) .{ .move = callee.value.place } else .{ .copy = callee.value.place };
}

/// Storing into `dest` (by `:=` or by handing it out as `&out`) must not bury a linear value it may still hold.
fn checkWrite(gpa: std.mem.Allocator, paths: []const nir.Place, off: usize, mod: *const nir.NirModule, f: *const nir.NirFn, dest: nir.Place, cm: BitSet, cy: BitSet, span: base.Span, intr: ?*const base.Interner, diags: ?*base.DiagnosticBag) !void {
    const db = diags orelse return;
    if (dest.root != .local) return;
    const dl = f.getLocal(dest.root.local);
    if (dl.is_param and dest.projs.len == 0) {
        if (dl.pass_mode == .out_view)
            try db.addError(gpa, .out_param_uninit, span, "cannot rebind an `&out` parameter", .{});
        if (dl.pass_mode == .mut_view and needsRefill(paths, off, dl.id.index(), cm)) {
            try db.addError(gpa, .mut_ref_uninit_on_return, span, "refill the target before reassigning `{s}`", .{intr.?.resolve(dl.name)});
        }
    }
    // Each dereference reads its pointer. Only the first can be the caller's empty slot.
    for (dest.projs, 0..) |pr, i| {
        if (pr != .deref) continue;
        const ptr = nir.Place{ .root = dest.root, .projs = dest.projs[0..i] };
        if (i == 0 and dl.pass_mode != .owned) {
            if (dl.is_param and dl.pass_mode == .out_view) continue;
            if (cm.isSet(dl.id.index())) continue;
        } else if (placeMayInit(paths, off, f.locals.len, ptr, cm)) continue;
        try reportMoved(gpa, f, ptr, span, intr, db);
        break;
    }
    if (dest.projs.len == 0) {
        if (dl.usage == .linear and cy.isSet(dl.id.index()) and dl.name != .empty)
            try db.addError(gpa, .linear_not_consumed, span, "cannot overwrite live linear value `{s}`", .{intr.?.resolve(dl.name)});
    } else if (mod.type_arena) |arena| if (mod.resolvePlace(arena, f, dest)) |rp| {
        if (isLinearWithArgs(arena, rp.ty, rp.type_args) and placeMayInit(paths, off, f.locals.len, dest, cy))
            try db.addError(gpa, .linear_not_consumed, span, "cannot overwrite live linear value through `{s}`", .{intr.?.resolve(placeName(f, dest))});
    };
}

fn transferBlock(gpa: std.mem.Allocator, paths: []const nir.Place, mod: *const nir.NirModule, f: *const nir.NirFn, bi: usize, summaries: []const FnSummary, cm: *BitSet, cy: *BitSet, lc: usize, intr: ?*const base.Interner, diags: ?*base.DiagnosticBag, drops: ?*std.ArrayList(DropDecision)) !void {
    const off = lc + mod.statics.items.len;
    const OpCtx = struct {
        gpa: std.mem.Allocator,
        paths: []const nir.Place,
        mod: *const nir.NirModule,
        f: *const nir.NirFn,
        cm: *BitSet,
        cy: *BitSet,
        lc: usize,
        off: usize,
        span: base.Span,
        intr: ?*const base.Interner,
        diags: ?*base.DiagnosticBag,
        fn go(c: @This(), op: nir.Operand) !void {
            if (op == .move and op.move.root == .local and c.f.getLocal(op.move.root.local).guard_binder) if (c.diags) |db|
                try db.addError(c.gpa, .borrow_conflict, c.span, "a `match` guard may only read its bindings; `{s}` cannot be moved here", .{c.intr.?.resolve(c.f.getLocal(op.move.root.local).name)});
            try checkOp(c.gpa, c.paths, c.mod, c.f, op, c.cm.*, c.lc, c.span, c.intr, c.diags);
            applyMove(c.paths, c.off, c.f, op, c.cm, c.cy);
        }
    };
    for (f.blocks[bi].stmts) |stmt| {
        const ctx = OpCtx{ .gpa = gpa, .paths = paths, .mod = mod, .f = f, .cm = cm, .cy = cy, .lc = lc, .off = off, .span = stmt.span, .intr = intr, .diags = diags };
        switch (stmt.kind) {
            .assign => |a| {
                try a.rvalue.forOperands(ctx, OpCtx.go);
                switch (a.rvalue) {
                    // `&out p` hands the callee an empty slot, so it overwrites whatever `p` still holds.
                    inline .borrow, .reborrow => |br| {
                        if (br.kind != .out) {
                            try checkOp(gpa, paths, mod, f, .{ .copy = br.place }, cm.*, lc, stmt.span, intr, diags);
                        } else {
                            if (diags) |db| for (br.place.projs) |pr| if (pr == .index) {
                                try db.addError(gpa, .borrow_conflict, stmt.span, "an `&out` argument cannot contain an index (rule 21)", .{});
                                break;
                            };
                            try checkWrite(gpa, paths, off, mod, f, br.place, cm.*, cy.*, stmt.span, intr, diags);
                        }
                    },
                    .len_of => |p| try checkOp(gpa, paths, mod, f, .{ .copy = p }, cm.*, lc, stmt.span, intr, diags),
                    else => {},
                }
                try checkWrite(gpa, paths, off, mod, f, a.dest, cm.*, cy.*, stmt.span, intr, diags);
                updatePlace(paths, off, f, a.dest, cm, cy, true);
            },
            .box_unbox => |bu| {
                try checkOp(gpa, paths, mod, f, .{ .move = nir.Place.local(bu.src) }, cm.*, lc, stmt.span, intr, diags);
                updatePlace(paths, off, f, nir.Place.local(bu.src), cm, cy, false);
                updatePlace(paths, off, f, nir.Place.local(bu.dest), cm, cy, true);
            },
            .call => |c| {
                for (c.args) |a| try OpCtx.go(ctx, a);
                if (calleeOperand(mod, f, c.callee)) |cop| try OpCtx.go(ctx, cop);
                // Forwarding an `&out` parameter to a callee `&out` slot overwrites its target too.
                for (c.args) |a| if (a.place()) |ap| if (ap.root == .local and ap.projs.len == 0) {
                    const al = f.getLocal(ap.root.local);
                    if (al.is_param and al.pass_mode == .out_view)
                        try checkWrite(gpa, paths, off, mod, f, .{ .root = ap.root, .projs = &.{.deref} }, cm.*, cy.*, stmt.span, intr, diags);
                };
                applyCallOutInit(paths, off, mod, f, summaries, c.callee, c.args, cm, cy);
                updatePlace(paths, off, f, c.dest, cm, cy, true);
            },
            .drop => |dr| if (f.getLocal(dr.local).usage == .affine) {
                const strat: DropStrategy = if (cm.isSet(dr.local.index())) .static_drop else if (!cy.isSet(dr.local.index())) .noop else .drop_flag;
                if (drops) |dd| try dd.append(gpa, .{ .point = stmt.point, .local = dr.local, .strategy = strat });
                cm.unset(dr.local.index());
                cy.unset(dr.local.index());
            },
            .scope_end => |lid| {
                const l = f.getLocal(lid);
                if (diags) |db| if (!l.guard_binder and l.usage == .linear and !(l.is_param and l.pass_mode == .out_view)) if (linearOwed(paths, off, mod, f, lid, cy.*)) |owed| {
                    const name = placeName(f, owed);
                    try db.addError(gpa, .linear_not_consumed, stmt.span, "linear value `{s}` leaves scope without being explicitly consumed", .{if (name != .empty) intr.?.resolve(name) else "<temporary>"});
                };
                if (!(l.is_param and (l.pass_mode == .mut_view or l.pass_mode == .out_view)))
                    updatePlace(paths, off, f, nir.Place.local(lid), cm, cy, false);
            },
            .activate_two_phase, .nop => {},
        }
    }
}
