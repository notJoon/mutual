const std = @import("std");
const base = @import("mutual_base");
const types = @import("mutual_types");
const nir = @import("mutual_nir");
const check = @import("mutual_check");

pub const MonoFn = struct {
    source_fn: types.FnId,
    mangled_name: []const u8,
    nir_fn: *const nir.NirFn,
    is_pure: bool,
    is_readonly: bool,
    param_noalias: []bool,
    param_is_zst: []bool,
    ret_is_zst: bool,
    cell_reuse_points: []nir.StmtPoint,
    /// The instance's type arguments (a closure body's are its owner instance's).
    type_args: []const types.MonoTypeId = &.{},
    /// Called with `tailcc`: it makes or receives a `become`, or it can be called through a value
    /// (its address is taken, or it is a closure body), where the caller cannot know any better.
    tailcc: bool = false,
};

pub const MonoModule = struct {
    checked: *const check.CheckedNirModule,
    /// Mutable so code generation can substitute field types of generic instances.
    type_arena: *types.TypeArena,
    fns: std.ArrayList(MonoFn) = .empty,
    arena: std.heap.ArenaAllocator,

    pub fn deinit(self: *MonoModule, gpa: std.mem.Allocator) void {
        for (self.fns.items) |f| {
            gpa.free(f.param_noalias);
            gpa.free(f.param_is_zst);
            gpa.free(f.cell_reuse_points);
        }
        self.fns.deinit(gpa);
        self.arena.deinit();
    }
};

pub const SizeAlign = struct { size: u32, align_b: u32, bits: u16 = 0 };

/// The type arguments in force while looking inside a generic type: a field's type parameter `i`
/// means `args[i]`, read in the enclosing environment `outer`. Layout never builds new types, so it
/// sees through any nesting (`[t; 2]`, `Option<t>`) of an instance's arguments.
const Env = struct { args: []const types.MonoTypeId, outer: ?*const Env = null };

/// `ty` with its outermost type parameters looked up, and the environment its own parts are read in.
fn resolve(arena: *const types.TypeArena, ty: types.MonoTypeId, env: ?*const Env) struct { ty: types.MonoTypeId, env: ?*const Env } {
    var t = ty;
    var e = env;
    while (arena.getMono(t) == .type_param) {
        const cur = e orelse break;
        const i = arena.getMono(t).type_param.index;
        if (i >= cur.args.len) break;
        t = cur.args[i];
        e = cur.outer;
    }
    return .{ .ty = t, .env = e };
}

/// A `&[T]`/`&str` (or `*const [T]`) is a pointer and a length; every other view is one pointer.
pub fn isFat(arena: *const types.TypeArena, ty: types.MonoTypeId) bool {
    return isFatIn(arena, ty, null);
}
fn isFatIn(arena: *const types.TypeArena, ty: types.MonoTypeId, env: ?*const Env) bool {
    const inner = switch (arena.getMono(ty)) {
        .ref_ty => |r| r.inner,
        .raw_ptr => |p| p.inner,
        else => return false,
    };
    return switch (arena.getMono(resolve(arena, inner, env).ty)) {
        .slice, .str_ty => true,
        else => false,
    };
}

/// Byte layout of every value type; code generation lays memory out by it and nothing else.
/// Structs and tuples keep declaration order. An enum is a `u32` tag, then one column per payload
/// position: payload field `i` sits at the same offset in every variant, so a place reaches it
/// without first asking which variant is active.
pub fn computeSizeAlign(arena: *const types.TypeArena, ty: types.MonoTypeId) SizeAlign {
    return sizeIn(arena, ty, null);
}

fn sizeIn(arena: *const types.TypeArena, ty0: types.MonoTypeId, env0: ?*const Env) SizeAlign {
    const r = resolve(arena, ty0, env0);
    const ty = r.ty;
    const env = r.env;
    return switch (arena.getMono(ty)) {
        .unit, .never => .{ .size = 0, .align_b = 1 },
        .bool_ty => .{ .size = 1, .align_b = 1, .bits = 1 },
        .char_ty => .{ .size = 4, .align_b = 4, .bits = 32 },
        .str_ty, .slice => .{ .size = 16, .align_b = 8, .bits = 128 },
        .ref_ty, .raw_ptr => if (isFatIn(arena, ty, env) or isDynPtr(arena, ty)) .{ .size = 16, .align_b = 8, .bits = 128 } else .{ .size = 8, .align_b = 8, .bits = 64 },
        .int_ty => |it| blk: {
            const bytes: u32 = (@as(u32, it.bits) + 7) / 8;
            break :blk .{ .size = bytes, .align_b = if (bytes <= 1) 1 else if (bytes <= 2) 2 else if (bytes <= 4) 4 else 8, .bits = it.bits };
        },
        .array => |a| blk: {
            const e = sizeIn(arena, a.elem, env);
            break :blk .{ .size = e.size * @as(u32, @intCast(a.len)), .align_b = e.align_b };
        },
        .tuple => |es| seqLayout(arena, es, env, es.len).whole,
        .named => |n| blk: {
            const td = arena.getTypeDef(n.def);
            if (isDynPtr(arena, ty)) break :blk .{ .size = 16, .align_b = 8, .bits = 128 };
            if (td.builtin == .box_ty or td.builtin == .mmio_ty) break :blk .{ .size = 8, .align_b = 8, .bits = 64 };
            if (td.builtin == .vec_ty) break :blk .{ .size = 24, .align_b = 8, .bits = 192 };
            const inner: Env = .{ .args = n.args, .outer = env };
            if (td.builtin == .reg_ty and n.args.len >= 1) break :blk sizeIn(arena, n.args[0], env);
            if (td.kind == .enum_def) break :blk enumColumn(arena, td, &inner, null).whole;
            break :blk seqLayout(arena, td.fields, &inner, td.fields.len).whole;
        },
        .fn_mono => .{ .size = 8, .align_b = 8, .bits = 64 },
        // A closure is laid out like a tuple of its environment fields, read in the owner's arguments.
        .closure => |c| blk: {
            const inner: Env = .{ .args = c.args, .outer = env };
            break :blk seqLayout(arena, arena.getClosure(c.id).field_types, &inner, arena.getClosure(c.id).field_types.len).whole;
        },
        // Only a `dyn` itself (never stored by value: it is always behind a pointer) and type
        // parameters, which code generation refuses (`hasTypeParam`), reach this.
        else => .{ .size = 8, .align_b = 8, .bits = 64 },
    };
}

/// `&dyn F`, `&mut dyn F` or `Box<dyn F>`: an environment pointer and a vtable pointer.
pub fn isDynPtr(arena: *const types.TypeArena, ty: types.MonoTypeId) bool {
    const inner = switch (arena.getMono(ty)) {
        .ref_ty => |r| r.inner,
        .named => |n| if (arena.getTypeDef(n.def).builtin == .box_ty and n.args.len == 1) n.args[0] else return false,
        else => return false,
    };
    const m = arena.getMono(inner);
    return m == .fn_mono and m.fn_mono.callable == .dyn_fn;
}

/// Does a value of this type own a Box (so dropping it frees something)?
pub fn ownsBox(arena: *const types.TypeArena, ty: types.MonoTypeId) bool {
    return ownsBoxIn(arena, ty, null);
}
fn ownsBoxIn(arena: *const types.TypeArena, ty0: types.MonoTypeId, env0: ?*const Env) bool {
    const r = resolve(arena, ty0, env0);
    return switch (arena.getMono(r.ty)) {
        .array => |arr| arr.len > 0 and ownsBoxIn(arena, arr.elem, r.env),
        .tuple => |es| for (es) |e| (if (ownsBoxIn(arena, e, r.env)) break true) else false,
        .closure => |c| blk: {
            const inner: Env = .{ .args = c.args, .outer = r.env };
            break :blk for (arena.getClosure(c.id).field_types) |e| (if (ownsBoxIn(arena, e, &inner)) break true) else false;
        },
        .named => |n| blk: {
            const td = arena.getTypeDef(n.def);
            if (td.builtin == .box_ty) break :blk true;
            if (td.builtin != .none and td.builtin != .option_ty and td.builtin != .result_ty) break :blk false;
            const inner: Env = .{ .args = n.args, .outer = r.env };
            for (td.fields) |f| if (ownsBoxIn(arena, f.ty, &inner)) break :blk true;
            for (td.variants) |v| for (v.fields) |f| if (ownsBoxIn(arena, f.ty, &inner)) break :blk true;
            break :blk false;
        },
        else => false,
    };
}

/// Does a type parameter survive in `ty`? None may reach code generation: its layout would be a guess.
pub fn hasTypeParam(arena: *const types.TypeArena, ty: types.MonoTypeId) bool {
    return switch (arena.getMono(ty)) {
        .type_param, .type_var => true,
        inline .ref_ty, .raw_ptr => |p| hasTypeParam(arena, p.inner),
        .array => |a| hasTypeParam(arena, a.elem),
        .slice => |e| hasTypeParam(arena, e),
        .tuple => |es| for (es) |e| (if (hasTypeParam(arena, e)) break true) else false,
        .named => |n| for (n.args) |e| (if (hasTypeParam(arena, e)) break true) else false,
        .closure => |c| for (c.args) |e| (if (hasTypeParam(arena, e)) break true) else false,
        .fn_mono => |f| hasTypeParam(arena, f.ret) or for (f.params) |e| (if (hasTypeParam(arena, e)) break true) else false,
        else => false,
    };
}

const Placed = struct { whole: SizeAlign, offset: u32 = 0 };

/// Lays out tuple elements or struct fields in order; `offset` is that of element `upto`.
fn seqLayout(arena: *const types.TypeArena, tys: anytype, env: ?*const Env, upto: usize) Placed {
    var off: u32 = 0;
    var max_a: u32 = 1;
    var at: u32 = 0;
    for (tys, 0..) |item, i| {
        const t = if (@TypeOf(item) == types.FieldDef) item.ty else item;
        const sa = sizeIn(arena, t, env);
        max_a = @max(max_a, sa.align_b);
        off = alignUp(off, sa.align_b);
        if (i == upto) at = off;
        off += sa.size;
    }
    return .{ .whole = .{ .size = alignUp(off, max_a), .align_b = max_a }, .offset = at };
}

/// The enum layout, and the offset of payload column `col` when given.
fn enumColumn(arena: *const types.TypeArena, td: *const types.TypeDef, env: ?*const Env, col: ?usize) Placed {
    var cols: usize = 0;
    for (td.variants) |v| cols = @max(cols, v.fields.len);
    var off: u32 = 4;
    var max_a: u32 = 4;
    var at: u32 = 0;
    for (0..cols) |c| {
        var size: u32 = 0;
        var al: u32 = 1;
        for (td.variants) |v| if (c < v.fields.len) {
            const sa = sizeIn(arena, v.fields[c].ty, env);
            size = @max(size, sa.size);
            al = @max(al, sa.align_b);
        };
        max_a = @max(max_a, al);
        off = alignUp(off, al);
        if (col != null and col.? == c) at = off;
        off += size;
    }
    return .{ .whole = .{ .size = alignUp(off, max_a), .align_b = max_a }, .offset = at };
}

/// Type and byte offset of field `index` (of `variant`, for an enum) inside a value of the
/// concrete type `ty`. The field type is the declared one with the type's arguments substituted.
pub fn fieldAt(arena: *types.TypeArena, gpa: std.mem.Allocator, ty: types.MonoTypeId, variant: u16, index: u16) !?struct { ty: types.MonoTypeId, offset: u32 } {
    switch (arena.getMono(ty)) {
        .tuple => |es| return if (index < es.len) .{ .ty = es[index], .offset = seqLayout(arena, es, null, index).offset } else null,
        .closure => |c| {
            const fts = arena.getClosure(c.id).field_types;
            if (index >= fts.len) return null;
            const env: Env = .{ .args = c.args };
            return .{ .ty = try substArgs(arena, gpa, fts[index], c.args), .offset = seqLayout(arena, fts, &env, index).offset };
        },
        .named => |n| {
            const td = arena.getTypeDef(n.def);
            const env: Env = .{ .args = n.args };
            const map = try gpa.alloc(types.SubstEntry, n.args.len);
            defer gpa.free(map);
            for (n.args, map, 0..) |a, *m, i| m.* = .{ .idx = @intCast(i), .repl = a };
            if (td.kind == .enum_def) {
                if (variant >= td.variants.len or index >= td.variants[variant].fields.len) return null;
                return .{ .ty = try arena.substitute(gpa, td.variants[variant].fields[index].ty, map, &.{}), .offset = enumColumn(arena, td, &env, index).offset };
            }
            if (index >= td.fields.len) return null;
            return .{ .ty = try arena.substitute(gpa, td.fields[index].ty, map, &.{}), .offset = seqLayout(arena, td.fields, &env, index).offset };
        },
        else => return null,
    }
}

/// `ty` (written in terms of a generic's parameters) with `args` put in.
pub fn substArgs(arena: *types.TypeArena, gpa: std.mem.Allocator, ty: types.MonoTypeId, args: []const types.MonoTypeId) !types.MonoTypeId {
    if (args.len == 0) return ty;
    const map = try gpa.alloc(types.SubstEntry, args.len);
    defer gpa.free(map);
    for (args, map, 0..) |a, *m, i| m.* = .{ .idx = @intCast(i), .repl = a };
    return arena.substitute(gpa, ty, map, &.{});
}

fn alignUp(v: u32, a: u32) u32 {
    return if (a <= 1) v else (v + a - 1) & ~(a - 1);
}

const Instance = struct { source: types.FnId, args: []const types.MonoTypeId, parent: ?usize };

/// Does the instance target `pat` (whose type parameters are the instance's own) describe `ty`? Binds them.
fn matchTarget(ta: *const types.TypeArena, pat: types.MonoTypeId, ty: types.MonoTypeId, binds: []?types.MonoTypeId) bool {
    const p = ta.getMono(pat);
    if (p == .type_param and p.type_param.index < binds.len) {
        const slot = &binds[p.type_param.index];
        if (slot.*) |b| return ta.sameTypes(&.{b}, &.{ty});
        slot.* = ty;
        return true;
    }
    if (pat == ty) return true;
    const t = ta.getMono(ty);
    if (std.meta.activeTag(p) != std.meta.activeTag(t)) return false;
    return switch (p) {
        .named => |n| n.def == t.named.def and n.args.len == t.named.args.len and for (n.args, t.named.args) |a, b| (if (!matchTarget(ta, a, b, binds)) break false) else true,
        .fn_mono => |f| blk: {
            const other = t.fn_mono;
            if (f.is_unsafe != other.is_unsafe or f.kind != other.kind or f.callable != other.callable or f.escape != other.escape or f.params.len != other.params.len) break :blk false;
            for (f.params, other.params) |a, b| if (!matchTarget(ta, a, b, binds)) break :blk false;
            break :blk matchTarget(ta, f.ret, other.ret, binds);
        },
        .raw_ptr => |r| r.is_mut == t.raw_ptr.is_mut and matchTarget(ta, r.inner, t.raw_ptr.inner, binds),
        .ref_ty => |r| r.kind == t.ref_ty.kind and matchTarget(ta, r.inner, t.ref_ty.inner, binds),
        .slice => |e| matchTarget(ta, e, t.slice, binds),
        .array => |a| a.len == t.array.len and matchTarget(ta, a.elem, t.array.elem, binds),
        .tuple => |es| es.len == t.tuple.len and for (es, t.tuple) |a, b| (if (!matchTarget(ta, a, b, binds)) break false) else true,
        else => ta.sameTypes(&.{pat}, &.{ty}),
    };
}

fn specializeCall(ta: *types.TypeArena, gpa: std.mem.Allocator, mod: *const nir.NirModule, queue: *std.ArrayList(Instance), parent: usize, subst: []const types.SubstEntry, arena: std.mem.Allocator, call: anytype, span: base.Span, diags: *base.DiagnosticBag) !bool {
    if (call.callee != .direct) return true;
    const inst = try instanceFor(ta, gpa, mod, queue, parent, subst, arena, call.callee.direct, call.type_args, span, diags) orelse return false;
    call.callee.direct = inst;
    return true;
}

/// The instance of `source_in` for `type_args` (written in the caller's terms), queued if new. A closure
/// body called or built with no type arguments shares its owner's, which are the caller's own.
fn instanceFor(ta: *types.TypeArena, gpa: std.mem.Allocator, mod: *const nir.NirModule, queue: *std.ArrayList(Instance), parent: usize, subst: []const types.SubstEntry, arena: std.mem.Allocator, source_in: types.FnId, type_args: []const types.MonoTypeId, span: base.Span, diags: *base.DiagnosticBag) !?types.FnId {
    var source = source_in;
    const target = mod.getFn(source);
    var args: []types.MonoTypeId = undefined;
    if (target.is_closure_body and type_args.len == 0) {
        args = try arena.alloc(types.MonoTypeId, target.generic_param_count);
        for (args, 0..) |*a, i| a.* = if (i < queue.items[parent].args.len) queue.items[parent].args[i] else .unit;
    } else {
        args = try arena.alloc(types.MonoTypeId, type_args.len);
        for (type_args, args) |ty, *arg| arg.* = try ta.substituteInstance(gpa, ty, subst);
    }
    // A call through a trait bound goes to the method of the instance for the now known trait arguments.
    for (mod.dispatch) |d| if (d.decl == source) {
        const pick = candidates: for (d.cands) |c| {
            if (args.len < d.trait_params or c.args.len != d.trait_params) continue;
            const binds = try arena.alloc(?types.MonoTypeId, c.impl_params.len);
            @memset(binds, null);
            for (c.args, args[0..d.trait_params]) |pat, ty| if (!matchTarget(ta, pat, ty, binds)) continue :candidates;
            for (binds, c.impl_params) |b, param| {
                const ty = b orelse continue :candidates;
                if (!ta.propsOf(ty).satisfies(param)) continue :candidates;
            }
            break .{ c, binds };
        } else {
            try diags.addError(gpa, .trait_not_implemented, span, "no instance provides this trait method for the type it is called on", .{});
            return null;
        };
        const inst_args = try arena.alloc(types.MonoTypeId, pick[1].len + (args.len - d.trait_params));
        for (pick[1], inst_args[0..pick[1].len]) |b, *a| a.* = b.?;
        @memcpy(inst_args[pick[1].len..], args[d.trait_params..]);
        source = pick[0].method;
        args = inst_args;
        break;
    };
    for (queue.items, 0..) |it, i| if (it.source == source and args.len == it.args.len and ta.sameTypes(args, it.args)) return @fromBackingInt(@intCast(i));
    var anc: ?usize = parent;
    while (anc) |i| : (anc = queue.items[i].parent) if (queue.items[i].source == source) {
        try diags.addError(gpa, .polymorphic_recursion_requires_dyn, span, "polymorphic recursion requires dyn", .{});
        return null;
    };
    try queue.append(arena, .{ .source = source, .args = args, .parent = parent });
    return @fromBackingInt(@intCast(queue.items.len - 1));
}

pub fn monomorphize(gpa: std.mem.Allocator, checked: *const check.CheckedNirModule, ta: *types.TypeArena, interner: *const base.Interner, diags: *base.DiagnosticBag) !MonoModule {
    var out = MonoModule{ .checked = checked, .type_arena = ta, .arena = std.heap.ArenaAllocator.init(gpa) };
    errdefer out.deinit(gpa);
    const arena = out.arena.allocator();

    var queue: std.ArrayList(Instance) = .empty;
    for (checked.nir_mod.fns.items) |f| if (f.generic_param_count == 0) try queue.append(arena, .{ .source = f.id, .args = &.{}, .parent = null });

    var index: usize = 0;
    while (index < queue.items.len) : (index += 1) {
        const item = queue.items[index];
        const src = checked.nir_mod.getFn(item.source);
        const f = try arena.create(nir.NirFn);
        f.* = src.*;
        const subst = try arena.alloc(types.SubstEntry, item.args.len);
        for (item.args, 0..) |arg, i| subst[i] = .{ .idx = @intCast(i), .repl = arg };
        f.locals = try arena.dupe(nir.NirLocal, src.locals);
        for (f.locals) |*l| l.ty = try ta.substituteInstance(gpa, l.ty, subst);
        f.ret_type = try ta.substituteInstance(gpa, f.ret_type, subst);
        f.blocks = try arena.dupe(nir.BasicBlock, src.blocks);
        for (f.blocks) |*bb| {
            bb.stmts = try arena.dupe(nir.Stmt, bb.stmts);
            for (bb.stmts) |*st| {
                if (st.kind == .call and !try specializeCall(ta, gpa, checked.nir_mod, &queue, index, subst, arena, &st.kind.call, st.span, diags)) return out;
                if (st.kind == .assign) switch (st.kind.assign.rvalue) {
                    inline .binary, .unary => |*op| op.operand_ty = try ta.substituteInstance(gpa, op.operand_ty, subst),
                    // What a function value or a closure calls is an instance too.
                    .fn_ref => |*r| r.fn_id = try instanceFor(ta, gpa, checked.nir_mod, &queue, index, subst, arena, r.fn_id, r.type_args, st.span, diags) orelse return out,
                    .aggregate => |*ag| if (ag.body != .none) {
                        ag.body = try instanceFor(ta, gpa, checked.nir_mod, &queue, index, subst, arena, ag.body, &.{}, st.span, diags) orelse return out;
                    },
                    else => {},
                };
            }
            if (bb.terminator.kind == .tail_call and !try specializeCall(ta, gpa, checked.nir_mod, &queue, index, subst, arena, &bb.terminator.kind.tail_call, bb.terminator.span, diags)) return out;
            if (bb.terminator.kind == .switch_int) bb.terminator.kind.switch_int.discr_ty = try ta.substituteInstance(gpa, bb.terminator.kind.switch_int.discr_ty, subst);
        }

        const param_noalias = try gpa.alloc(bool, f.param_count);
        errdefer gpa.free(param_noalias);
        const param_is_zst = try gpa.alloc(bool, f.param_count);
        errdefer gpa.free(param_is_zst);
        for (0..f.param_count) |pi| {
            const pl = f.param(pi);
            param_noalias[pi] = pl.pass_mode == .mut_view or pl.pass_mode == .out_view;
            param_is_zst[pi] = computeSizeAlign(ta, pl.ty).size == 0;
        }
        var reuse_pts: std.ArrayList(nir.StmtPoint) = .empty;
        defer reuse_pts.deinit(gpa);
        for (checked.cell_reuses) |cr| if (cr.fn_id == f.id) try reuse_pts.append(gpa, cr.box_new_point);
        const mem = inspectMemEffects(f);
        try out.fns.append(gpa, .{
            .source_fn = item.source,
            .mangled_name = if (f.is_closure_body) try std.fmt.allocPrint(arena, "closure.{d}", .{index}) else if (item.args.len == 0 and !sharesName(checked.nir_mod, f)) interner.resolve(f.name) else try std.fmt.allocPrint(arena, "{s}.inst.{d}", .{ interner.resolve(f.name), index }),
            .nir_fn = f,
            .is_pure = mem.is_pure,
            .is_readonly = mem.is_readonly,
            .param_noalias = param_noalias,
            .param_is_zst = param_is_zst,
            .ret_is_zst = computeSizeAlign(ta, f.ret_type).size == 0,
            .cell_reuse_points = try reuse_pts.toOwnedSlice(gpa),
            .type_args = item.args,
            .tailcc = f.has_body and f.is_closure_body,
        });
    }
    // Which bodies `become` touches, and which can be called through a value.
    for (out.fns.items) |*mf| for (mf.nir_fn.blocks) |bb| {
        if (bb.terminator.kind == .tail_call) {
            mf.tailcc = true;
            if (bb.terminator.kind.tail_call.callee == .direct) out.fns.items[bb.terminator.kind.tail_call.callee.direct.index()].tailcc = true;
        }
        for (bb.stmts) |st| if (st.kind == .assign and st.kind.assign.rvalue == .fn_ref) {
            out.fns.items[st.kind.assign.rvalue.fn_ref.fn_id.index()].tailcc = true;
        };
    };
    for (out.fns.items) |*mf| if (!mf.nir_fn.has_body) {
        mf.tailcc = false;
    };
    return out;
}

/// Instance methods of one trait (and same-named local functions) share a source name; only a name
/// that is unique among bodied functions can be the symbol as is.
fn sharesName(mod: *const nir.NirModule, f: *const nir.NirFn) bool {
    for (mod.fns.items) |g| if (g.id != f.id and g.name == f.name and g.has_body and !g.is_closure_body) return true;
    return false;
}

fn inspectMemEffects(f: *const nir.NirFn) struct { is_pure: bool, is_readonly: bool } {
    if (!f.has_body) return .{ .is_pure = false, .is_readonly = false };
    var write_or_call = false;
    var read = false;
    for (f.blocks) |blk| {
        for (blk.stmts) |st| switch (st.kind) {
            .call => write_or_call = true,
            .assign => |a| {
                if (a.rvalue == .box_new or a.rvalue == .mmio_read or a.dest.root == .static_var) write_or_call = true;
                if (a.rvalue == .use) if (a.rvalue.use.place()) |p| if (p.root == .static_var) {
                    read = true;
                };
            },
            else => {},
        };
        if (blk.terminator.kind == .tail_call or blk.terminator.kind == .abort) write_or_call = true;
    }
    return .{ .is_pure = !write_or_call and !read, .is_readonly = !write_or_call };
}

test "layout: declaration order, nested generic arguments, zero-sized types" {
    const gpa = std.testing.allocator;
    var arena = try types.TypeArena.init(gpa);
    defer arena.deinit(gpa);
    // type W<t>(tag: u8, xs: [t; 2], after: u8) at t = u8: the array is 2 bytes, not 2 * 8.
    const t0 = try arena.addMono(gpa, .{ .type_param = .{ .owner = 0, .index = 0, .name = .empty } });
    const arr_t = try arena.addMono(gpa, .{ .array = .{ .elem = t0, .len = 2 } });
    const flds = [_]types.FieldDef{ .{ .name = .empty, .ty = .u8_ty }, .{ .name = .empty, .ty = arr_t }, .{ .name = .empty, .ty = .u8_ty } };
    const w = try arena.addTypeDef(gpa, .{ .id = undefined, .name = .empty, .kind = .struct_def, .fields = &flds });
    const w_u8 = try arena.addMono(gpa, .{ .named = .{ .def = w, .args = &.{.u8_ty} } });
    const w_u64 = try arena.addMono(gpa, .{ .named = .{ .def = w, .args = &.{.u64_ty} } });
    try std.testing.expectEqual(@as(u32, 4), computeSizeAlign(&arena, w_u8).size);
    try std.testing.expectEqual(@as(u32, 32), computeSizeAlign(&arena, w_u64).size);
    const after = (try fieldAt(&arena, gpa, w_u8, 0, 2)).?;
    try std.testing.expectEqual(@as(u32, 3), after.offset);
    const xs = (try fieldAt(&arena, gpa, w_u8, 0, 1)).?;
    try std.testing.expect(!hasTypeParam(&arena, xs.ty));
    try std.testing.expectEqual(@as(u32, 2), computeSizeAlign(&arena, xs.ty).size);
    const empty = try arena.addTypeDef(gpa, .{ .id = undefined, .name = .empty, .kind = .struct_def, .fields = &.{} });
    try std.testing.expectEqual(@as(u32, 0), computeSizeAlign(&arena, try arena.addMono(gpa, .{ .named = .{ .def = empty, .args = &.{} } })).size);
}
