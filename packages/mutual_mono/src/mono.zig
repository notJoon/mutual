const std = @import("std");
const base = @import("mutual_base");
const types = @import("mutual_types");
const nir = @import("mutual_nir");
const check = @import("mutual_check");

pub const FieldLayout = struct { source_index: u16, name: base.SymbolId, ty: types.MonoTypeId, byte_offset: u32 = 0 };
pub const TypeLayout = struct {
    def_id: types.TypeDefId,
    size_bytes: u32,
    align_bytes: u32,
    is_zst: bool,
    fields: []FieldLayout,
    pub fn deinit(self: *TypeLayout, gpa: std.mem.Allocator) void {
        if (self.fields.len > 0) gpa.free(self.fields);
    }
};
pub const WitnessTable = struct { type_name: []const u8, size_bytes: u32, align_bytes: u32 };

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
};

pub const MonoModule = struct {
    checked: *const check.CheckedNirModule,
    type_arena: *const types.TypeArena,
    layouts: std.ArrayList(TypeLayout) = .empty,
    fns: std.ArrayList(MonoFn) = .empty,
    witnesses: std.ArrayList(WitnessTable) = .empty,
    arena: std.heap.ArenaAllocator,

    pub fn deinit(self: *MonoModule, gpa: std.mem.Allocator) void {
        for (self.layouts.items) |*l| l.deinit(gpa);
        self.layouts.deinit(gpa);
        for (self.fns.items) |f| {
            gpa.free(f.param_noalias);
            gpa.free(f.param_is_zst);
            gpa.free(f.cell_reuse_points);
        }
        self.fns.deinit(gpa);
        self.witnesses.deinit(gpa);
        self.arena.deinit();
    }

    pub fn layoutOf(self: *const MonoModule, def_id: types.TypeDefId) ?*const TypeLayout {
        for (self.layouts.items) |*l| if (l.def_id == def_id) return l;
        return null;
    }
};

pub const SizeAlign = struct { size: u32, align_b: u32, bits: u16 = 0 };

/// A `&[T]`/`&str` (or `*const [T]`) is a pointer and a length; every other view is one pointer.
pub fn isFat(arena: *const types.TypeArena, ty: types.MonoTypeId) bool {
    const inner = switch (arena.getMono(ty)) {
        .ref_ty => |r| r.inner,
        .raw_ptr => |p| p.inner,
        else => return false,
    };
    return switch (arena.getMono(inner)) {
        .slice, .str_ty => true,
        else => false,
    };
}

/// A field's declared type with the containing type's arguments put in.
/// ponytail: only a bare type parameter is substituted (as in `stepProjection`); `[t; 4]` would need `TypeArena.substitute`.
pub fn argOf(arena: *const types.TypeArena, fty: types.MonoTypeId, args: []const types.MonoTypeId) types.MonoTypeId {
    const m = arena.getMono(fty);
    return if (m == .type_param and m.type_param.index < args.len) args[m.type_param.index] else fty;
}

/// Byte layout of every value type; code generation lays memory out by it and nothing else.
/// Structs and tuples keep declaration order. An enum is a `u32` tag, then one column per payload
/// position: payload field `i` sits at the same offset in every variant, so a place reaches it
/// without first asking which variant is active.
pub fn computeSizeAlign(arena: *const types.TypeArena, ty: types.MonoTypeId) SizeAlign {
    return switch (arena.getMono(ty)) {
        .unit, .never => .{ .size = 0, .align_b = 1 },
        .bool_ty => .{ .size = 1, .align_b = 1, .bits = 1 },
        .char_ty => .{ .size = 4, .align_b = 4, .bits = 32 },
        .str_ty, .slice => .{ .size = 16, .align_b = 8, .bits = 128 },
        .ref_ty, .raw_ptr => if (isFat(arena, ty)) .{ .size = 16, .align_b = 8, .bits = 128 } else .{ .size = 8, .align_b = 8, .bits = 64 },
        .int_ty => |it| blk: {
            const bytes: u32 = (@as(u32, it.bits) + 7) / 8;
            break :blk .{ .size = bytes, .align_b = if (bytes <= 1) 1 else if (bytes <= 2) 2 else if (bytes <= 4) 4 else 8, .bits = it.bits };
        },
        .array => |a| blk: {
            const e = computeSizeAlign(arena, a.elem);
            break :blk .{ .size = e.size * @as(u32, @intCast(a.len)), .align_b = e.align_b };
        },
        .tuple => |es| seqLayout(arena, es, &.{}, es.len).whole,
        .named => |n| blk: {
            const td = arena.getTypeDef(n.def);
            if (td.builtin == .box_ty or td.builtin == .mmio_ty) break :blk .{ .size = 8, .align_b = 8, .bits = 64 };
            if (td.builtin == .vec_ty) break :blk .{ .size = 24, .align_b = 8, .bits = 192 };
            if (td.builtin == .reg_ty and n.args.len >= 1) break :blk computeSizeAlign(arena, n.args[0]);
            if (td.kind == .enum_def) break :blk enumColumn(arena, td, n.args, null).whole;
            break :blk seqLayout(arena, td.fields, n.args, td.fields.len).whole;
        },
        else => .{ .size = 8, .align_b = 8, .bits = 64 },
    };
}

const Placed = struct { whole: SizeAlign, offset: u32 = 0 };

/// Lays out tuple elements or struct fields in order; `offset` is that of element `upto`.
fn seqLayout(arena: *const types.TypeArena, tys: anytype, args: []const types.MonoTypeId, upto: usize) Placed {
    var off: u32 = 0;
    var max_a: u32 = 1;
    var at: u32 = 0;
    for (tys, 0..) |item, i| {
        const t = if (@TypeOf(item) == types.FieldDef) item.ty else item;
        const sa = computeSizeAlign(arena, argOf(arena, t, args));
        max_a = @max(max_a, sa.align_b);
        off = alignUp(off, sa.align_b);
        if (i == upto) at = off;
        off += sa.size;
    }
    return .{ .whole = .{ .size = alignUp(off, max_a), .align_b = max_a }, .offset = at };
}

/// The enum layout, and the offset of payload column `col` when given.
fn enumColumn(arena: *const types.TypeArena, td: *const types.TypeDef, args: []const types.MonoTypeId, col: ?usize) Placed {
    var cols: usize = 0;
    for (td.variants) |v| cols = @max(cols, v.fields.len);
    var off: u32 = 4;
    var max_a: u32 = 4;
    var at: u32 = 0;
    for (0..cols) |c| {
        var size: u32 = 0;
        var al: u32 = 1;
        for (td.variants) |v| if (c < v.fields.len) {
            const sa = computeSizeAlign(arena, argOf(arena, v.fields[c].ty, args));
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

/// Type and byte offset of field `index` (of `variant`, for an enum) inside a value of type `ty`.
pub fn fieldAt(arena: *const types.TypeArena, ty: types.MonoTypeId, variant: u16, index: u16) ?struct { ty: types.MonoTypeId, offset: u32 } {
    switch (arena.getMono(ty)) {
        .tuple => |es| return if (index < es.len) .{ .ty = es[index], .offset = seqLayout(arena, es, &.{}, index).offset } else null,
        .named => |n| {
            const td = arena.getTypeDef(n.def);
            if (td.kind == .enum_def) {
                if (variant >= td.variants.len or index >= td.variants[variant].fields.len) return null;
                return .{ .ty = argOf(arena, td.variants[variant].fields[index].ty, n.args), .offset = enumColumn(arena, td, n.args, index).offset };
            }
            if (index >= td.fields.len) return null;
            return .{ .ty = argOf(arena, td.fields[index].ty, n.args), .offset = seqLayout(arena, td.fields, n.args, index).offset };
        },
        else => return null,
    }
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
    // A call through a trait bound goes to the method of the instance for the now known receiver type.
    for (mod.dispatch) |d| if (d.decl == source) {
        const pick = for (d.cands) |c| {
            const binds = try arena.alloc(?types.MonoTypeId, c.impl_params);
            @memset(binds, null);
            if (args.len > 0 and matchTarget(ta, c.target, args[0], binds)) break .{ c, binds };
        } else {
            try diags.addError(gpa, .trait_not_implemented, span, "no instance provides this trait method for the type it is called on", .{});
            return null;
        };
        const inst_args = try arena.alloc(types.MonoTypeId, pick[1].len + (args.len - d.trait_params));
        for (pick[1], inst_args[0..pick[1].len]) |b, *a| a.* = b orelse .unit;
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

    for (ta.type_defs.items) |td| if (td.builtin == .none) {
        const layout = try layoutTypeDef(gpa, ta, &td);
        try out.layouts.append(gpa, layout);
        try out.witnesses.append(gpa, .{ .type_name = try arena.dupe(u8, interner.resolve(td.name)), .size_bytes = layout.size_bytes, .align_bytes = layout.align_bytes });
    };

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
        });
    }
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

fn layoutTypeDef(gpa: std.mem.Allocator, arena: *const types.TypeArena, td: *const types.TypeDef) !TypeLayout {
    const flayouts = try gpa.alloc(FieldLayout, td.fields.len);
    errdefer gpa.free(flayouts);
    for (td.fields, 0..) |f, i| flayouts[i] = .{ .source_index = @intCast(i), .name = f.name, .ty = f.ty };
    if (td.layout == .default) {
        const Ctx = struct {
            arena: *const types.TypeArena,
            pub fn lessThan(ctx: @This(), a: FieldLayout, b: FieldLayout) bool {
                return computeSizeAlign(ctx.arena, a.ty).align_b > computeSizeAlign(ctx.arena, b.ty).align_b;
            }
        };
        std.mem.sort(FieldLayout, flayouts, Ctx{ .arena = arena }, Ctx.lessThan);
    }
    var off: u32 = 0;
    var max_a: u32 = 1;
    for (flayouts) |*fl| {
        const sa = computeSizeAlign(arena, fl.ty);
        max_a = @max(max_a, sa.align_b);
        off = alignUp(off, sa.align_b);
        fl.byte_offset = off;
        off += sa.size;
    }
    const total = alignUp(off, max_a);
    return .{ .def_id = td.id, .size_bytes = total, .align_bytes = max_a, .is_zst = total == 0, .fields = flayouts };
}

test "Layout engine supports reordered struct, C-ABI extern struct, and ZST tokens" {
    const gpa = std.testing.allocator;
    var arena = try types.TypeArena.init(gpa);
    defer arena.deinit(gpa);
    const flds = [_]types.FieldDef{ .{ .name = .empty, .ty = .u8_ty }, .{ .name = .empty, .ty = .u64_ty }, .{ .name = .empty, .ty = .u8_ty } };
    var dl = try layoutTypeDef(gpa, &arena, &.{ .id = @fromBackingInt(@intCast(1)), .name = .empty, .kind = .struct_def, .layout = .default, .fields = &flds });
    defer dl.deinit(gpa);
    var el = try layoutTypeDef(gpa, &arena, &.{ .id = @fromBackingInt(@intCast(2)), .name = .empty, .kind = .struct_def, .layout = .@"extern", .fields = &flds });
    defer el.deinit(gpa);
    var zl = try layoutTypeDef(gpa, &arena, &.{ .id = @fromBackingInt(@intCast(3)), .name = .empty, .kind = .struct_def, .is_linear = true, .fields = &.{} });
    defer zl.deinit(gpa);
    try std.testing.expectEqual(@as(u32, 16), dl.size_bytes);
    try std.testing.expectEqual(@as(u32, 24), el.size_bytes);
    try std.testing.expect(zl.is_zst and zl.size_bytes == 0);
}
