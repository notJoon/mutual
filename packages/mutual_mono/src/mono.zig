const std = @import("std");
const base = @import("mutual_base");
const types = @import("mutual_types");
const nir = @import("mutual_nir");
const check = @import("mutual_check");

const Interner = base.Interner;
const DiagnosticBag = base.DiagnosticBag;

pub const FieldLayout = struct {
    source_index: u16,
    name: base.SymbolId,
    ty: types.MonoTypeId,
    byte_offset: u32 = 0,
    bit_offset: u16 = 0,
    bit_width: u16 = 0,
};

pub const TypeLayout = struct {
    def_id: types.TypeDefId,
    size_bytes: u32,
    align_bytes: u32,
    is_zst: bool,
    is_packed: bool = false,
    packed_backing_bits: u16 = 0,
    fields: []FieldLayout,

    pub fn deinit(self: *TypeLayout, gpa: std.mem.Allocator) void {
        if (self.fields.len > 0) gpa.free(self.fields);
    }
};

/// Runtime witness table for `dyn for<T>` and `for<T> fn` (design doc p. 7 & 15):
/// `(size, align, move_fn, drop_fn)`.
pub const WitnessTable = struct {
    type_name: []const u8,
    size_bytes: u32,
    align_bytes: u32,
    move_fn_symbol: []const u8,
    drop_fn_symbol: []const u8,
};

pub const MonoFn = struct {
    source_fn: types.FnId,
    mangled_name: []const u8,
    nir_fn: *const nir.NirFn,
    /// Summary properties carried to backend for `noalias` and exact `memory(...)` attributes!
    is_pure: bool, // fx, rd, wr all empty
    is_readonly: bool, // wr empty and !fx.alloc
    has_alloc: bool,
    has_panic: bool,
    has_block: bool,
    /// Parameter ABI flags: true if parameter is exclusive view (`&mut`/`&out`) -> LLVM `noalias`!
    param_noalias: []bool,
    /// Parameter ZST flags: true if zero-sized capability token -> erased in codegen!
    param_is_zst: []bool,
    ret_is_zst: bool,
    cell_reuse_points: []nir.StmtPoint,
};

/// Monomorphized IR produced by Stage 7 (`mutual_mono`).
/// Consumed exclusively by Stage 8 (`mutual_codegen`).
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
        for (self.layouts.items) |*l| {
            if (l.def_id == def_id) return l;
        }
        return null;
    }
};

pub fn computeSizeAlign(arena: *const types.TypeArena, ty: types.MonoTypeId) struct { size: u32, align_b: u32, bits: u16 } {
    return switch (arena.getMono(ty)) {
        .unit, .never => .{ .size = 0, .align_b = 1, .bits = 0 },
        .bool_ty => .{ .size = 1, .align_b = 1, .bits = 1 },
        .char_ty => .{ .size = 4, .align_b = 4, .bits = 32 },
        .str_ty => .{ .size = 16, .align_b = 8, .bits = 128 }, // ptr + len fat slice
        .int_ty => |it| blk: {
            const bytes: u32 = (@as(u32, it.bits) + 7) / 8;
            const al: u32 = if (bytes <= 1) 1 else if (bytes <= 2) 2 else if (bytes <= 4) 4 else 8;
            break :blk .{ .size = bytes, .align_b = al, .bits = it.bits };
        },
        .ref_ty, .raw_ptr, .fn_mono => .{ .size = 8, .align_b = 8, .bits = 64 },
        .slice => .{ .size = 16, .align_b = 8, .bits = 128 },
        .array => |a| blk: {
            const elem = computeSizeAlign(arena, a.elem);
            break :blk .{ .size = elem.size * @as(u32, @intCast(a.len)), .align_b = elem.align_b, .bits = 0 };
        },
        .named => |n| blk: {
            const td = arena.getTypeDef(n.def);
            if (td.builtin == .box_ty or td.builtin == .mmio_ty) break :blk .{ .size = 8, .align_b = 8, .bits = 64 };
            if (td.builtin == .vec_ty) break :blk .{ .size = 24, .align_b = 8, .bits = 192 };
            if (td.builtin == .reg_ty and n.args.len >= 1) break :blk computeSizeAlign(arena, n.args[0]);
            if (td.fields.len == 0 and td.variants.len == 0) break :blk .{ .size = 0, .align_b = 1, .bits = 0 };
            var total: u32 = 0;
            var max_a: u32 = 1;
            for (td.fields) |f| {
                const sa = computeSizeAlign(arena, f.ty);
                max_a = @max(max_a, sa.align_b);
                total = alignUp(total, sa.align_b) + sa.size;
            }
            break :blk .{ .size = alignUp(total, max_a), .align_b = max_a, .bits = 0 };
        },
        else => .{ .size = 8, .align_b = 8, .bits = 64 },
    };
}

fn alignUp(val: u32, alignment: u32) u32 {
    if (alignment <= 1) return val;
    return (val + alignment - 1) & ~(alignment - 1);
}

const Instance = struct { source: types.FnId, args: []const types.MonoTypeId, parent: ?usize };

fn specializeCall(types_arena: *types.TypeArena, gpa: std.mem.Allocator, queue: *std.ArrayList(Instance), parent: usize, subst: []const types.SubstEntry, arena: std.mem.Allocator, call: anytype) !void {
    if (call.callee != .direct) return;
    const source = call.callee.direct;
    const args = try arena.alloc(types.MonoTypeId, call.type_args.len);
    for (call.type_args, args) |ty, *arg| arg.* = try types_arena.substitute(gpa, ty, subst, &.{});
    for (queue.items, 0..) |item, i| {
        if (item.source != source or args.len != item.args.len) continue;
        if (types_arena.sameTypes(args, item.args)) {
            call.callee.direct = @fromBackingInt(@intCast(i));
            return;
        }
    }
    var ancestor: ?usize = parent;
    while (ancestor) |i| {
        if (queue.items[i].source == source) return error.PolymorphicRecursion;
        ancestor = queue.items[i].parent;
    }
    call.callee.direct = @fromBackingInt(@intCast(queue.items.len));
    try queue.append(arena, .{ .source = source, .args = args, .parent = parent });
}

/// Stage 7: Monomorphize a `CheckedNirModule`, compute struct/extern/packed layouts,
/// erase ZST capability tokens, and generate `dyn` witness tables!
pub fn monomorphize(
    gpa: std.mem.Allocator,
    checked: *const check.CheckedNirModule,
    type_arena: *types.TypeArena,
    interner: *const Interner,
    diags: *DiagnosticBag,
) !MonoModule {
    var out = MonoModule{
        .checked = checked,
        .type_arena = type_arena,
        .arena = std.heap.ArenaAllocator.init(gpa),
    };
    errdefer out.deinit(gpa);

    // 1. Compute concrete layouts for all user type definitions
    for (type_arena.type_defs.items) |td| {
        if (td.builtin != .none) continue;
        const layout = try layoutTypeDef(gpa, type_arena, &td);
        try out.layouts.append(gpa, layout);

        // Emit witness table entry for every concrete user type (usable by `dyn for<T>`)
        const tname = interner.resolve(td.name);
        const move_sym = try std.fmt.allocPrint(out.arena.allocator(), "__mutual_move_{s}", .{tname});
        const drop_sym = try std.fmt.allocPrint(out.arena.allocator(), "__mutual_drop_{s}", .{tname});
        try out.witnesses.append(gpa, .{
            .type_name = try out.arena.allocator().dupe(u8, tname),
            .size_bytes = layout.size_bytes,
            .align_bytes = layout.align_bytes,
            .move_fn_symbol = move_sym,
            .drop_fn_symbol = drop_sym,
        });
    }

    const arena = out.arena.allocator();

    var queue: std.ArrayList(Instance) = .empty;
    for (checked.nir_mod.fns.items) |f| if (f.generic_param_count == 0) {
        try queue.append(arena, .{ .source = f.id, .args = &.{}, .parent = null });
    };
    var index: usize = 0;
    while (index < queue.items.len) : (index += 1) {
        const item = queue.items[index];
        const source = checked.nir_mod.getFn(item.source);
        const f = try arena.create(nir.NirFn);
        f.* = source.*;
        const subst = try arena.alloc(types.SubstEntry, item.args.len);
        for (item.args, 0..) |arg, i| subst[i] = .{ .idx = @intCast(i), .repl = arg };
        f.locals = try arena.dupe(nir.NirLocal, source.locals);
        for (f.locals) |*local| local.ty = try type_arena.substitute(gpa, local.ty, subst, &.{});
        f.ret_type = try type_arena.substitute(gpa, f.ret_type, subst, &.{});
        f.blocks = try arena.dupe(nir.BasicBlock, source.blocks);
        for (f.blocks) |*bb| {
            bb.stmts = try arena.dupe(nir.Stmt, bb.stmts);
            for (bb.stmts) |*stmt| if (stmt.kind == .call) {
                specializeCall(type_arena, gpa, &queue, index, subst, arena, &stmt.kind.call) catch |err| switch (err) {
                    error.PolymorphicRecursion => {
                        try diags.addError(gpa, .polymorphic_recursion_requires_dyn, stmt.span, "polymorphic recursion requires dyn", .{});
                        return out;
                    },
                    else => return err,
                };
            };
            if (bb.terminator.kind == .tail_call) specializeCall(type_arena, gpa, &queue, index, subst, arena, &bb.terminator.kind.tail_call) catch |err| switch (err) {
                error.PolymorphicRecursion => {
                    try diags.addError(gpa, .polymorphic_recursion_requires_dyn, bb.terminator.span, "polymorphic recursion requires dyn", .{});
                    return out;
                },
                else => return err,
            };
            for (bb.stmts) |*stmt| {
                if (stmt.kind != .assign) continue;
                switch (stmt.kind.assign.rvalue) {
                    inline .binary, .unary => |*op| op.operand_ty = try type_arena.substitute(gpa, op.operand_ty, subst, &.{}),
                    else => {},
                }
            }
            if (bb.terminator.kind == .switch_int) bb.terminator.kind.switch_int.discr_ty = try type_arena.substitute(gpa, bb.terminator.kind.switch_int.discr_ty, subst, &.{});
        }
        const sum = checked.summaryOf(f.id);
        const param_noalias = try gpa.alloc(bool, f.param_count);
        errdefer gpa.free(param_noalias);
        const param_is_zst = try gpa.alloc(bool, f.param_count);
        errdefer gpa.free(param_is_zst);

        for (0..f.param_count) |pi| {
            const pl = f.getLocal(@fromBackingInt(@intCast(@as(u32, @intCast(pi)))));
            // All live exclusive view parameters get `noalias` (design doc p. 15)!
            param_noalias[pi] = (pl.pass_mode == .mut_view or pl.pass_mode == .out_view);
            param_is_zst[pi] = (computeSizeAlign(type_arena, pl.ty).size == 0);
        }

        var reuse_pts: std.ArrayList(nir.StmtPoint) = .empty;
        defer reuse_pts.deinit(gpa);
        for (checked.cell_reuses) |cr| {
            if (cr.fn_id == f.id) try reuse_pts.append(gpa, cr.box_new_point);
        }

        const mangled = if (item.args.len == 0) interner.resolve(f.name) else try std.fmt.allocPrint(arena, "{s}.inst.{d}", .{ interner.resolve(f.name), index });
        try out.fns.append(gpa, .{
            .source_fn = item.source,
            .mangled_name = mangled,
            .nir_fn = f,
            .is_pure = sum.isConstEvaluable(),
            .is_readonly = sum.wr.items.len == 0 and !sum.fx.alloc and !sum.fx.block,
            .has_alloc = sum.fx.alloc,
            .has_panic = sum.fx.panic,
            .has_block = sum.fx.block,
            .param_noalias = param_noalias,
            .param_is_zst = param_is_zst,
            .ret_is_zst = (computeSizeAlign(type_arena, f.ret_type).size == 0),
            .cell_reuse_points = try reuse_pts.toOwnedSlice(gpa),
        });
    }

    return out;
}

fn layoutTypeDef(gpa: std.mem.Allocator, arena: *const types.TypeArena, td: *const types.TypeDef) !TypeLayout {
    var flayouts = try gpa.alloc(FieldLayout, td.fields.len);
    errdefer gpa.free(flayouts);

    for (td.fields, 0..) |f, i| {
        flayouts[i] = .{
            .source_index = @intCast(i),
            .name = f.name,
            .ty = f.ty,
        };
    }

    switch (td.layout) {
        .packed_int => |backing| {
            var bit_pos: u16 = 0;
            for (flayouts) |*fl| {
                const sa = computeSizeAlign(arena, fl.ty);
                fl.bit_offset = bit_pos;
                fl.bit_width = sa.bits;
                bit_pos += sa.bits;
            }
            const backing_bytes: u32 = (@as(u32, backing.bits) + 7) / 8;
            return .{
                .def_id = td.id,
                .size_bytes = backing_bytes,
                .align_bytes = @max(1, @min(8, backing_bytes)),
                .is_zst = backing.bits == 0,
                .is_packed = true,
                .packed_backing_bits = backing.bits,
                .fields = flayouts,
            };
        },
        .@"extern" => {
            // C ABI: preserve source declaration order!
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
            return .{
                .def_id = td.id,
                .size_bytes = total,
                .align_bytes = max_a,
                .is_zst = total == 0,
                .fields = flayouts,
            };
        },
        .default => {
            // Default mutual struct: compiler reorders fields by alignment descending to minimize padding (p. 14 & 16)!
            const Ctx = struct {
                arena: *const types.TypeArena,
                pub fn lessThan(ctx: @This(), a: FieldLayout, b: FieldLayout) bool {
                    const aa = computeSizeAlign(ctx.arena, a.ty).align_b;
                    const ba = computeSizeAlign(ctx.arena, b.ty).align_b;
                    return aa > ba;
                }
            };
            std.mem.sort(FieldLayout, flayouts, Ctx{ .arena = arena }, Ctx.lessThan);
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
            return .{
                .def_id = td.id,
                .size_bytes = total,
                .align_bytes = max_a,
                .is_zst = total == 0,
                .fields = flayouts,
            };
        },
    }
}

test "Layout engine supports reordered struct, C-ABI extern struct, packed struct(u8), and ZST tokens" {
    const gpa = std.testing.allocator;
    var arena = try types.TypeArena.init(gpa);
    defer arena.deinit(gpa);

    const u3_ty = try arena.addMono(gpa, .{ .int_ty = .{ .signed = false, .bits = 3 } });
    const u2_ty = try arena.addMono(gpa, .{ .int_ty = .{ .signed = false, .bits = 2 } });

    // packed struct LineStatus(u8) { data_ready: bool, overrun: bool, _r0: u3, thr_empty: bool, _r1: u2 }
    const packed_td = types.TypeDef{
        .id = @fromBackingInt(@intCast(0)),
        .name = .empty,
        .kind = .struct_def,
        .layout = .{ .packed_int = .{ .signed = false, .bits = 8 } },
        .fields = &.{
            .{ .name = .empty, .ty = .bool_ty },
            .{ .name = .empty, .ty = .bool_ty },
            .{ .name = .empty, .ty = u3_ty },
            .{ .name = .empty, .ty = .bool_ty },
            .{ .name = .empty, .ty = u2_ty },
        },
    };
    var pl = try layoutTypeDef(gpa, &arena, &packed_td);
    defer pl.deinit(gpa);
    try std.testing.expectEqual(@as(u32, 1), pl.size_bytes);
    try std.testing.expectEqual(@as(u16, 0), pl.fields[0].bit_offset);
    try std.testing.expectEqual(@as(u16, 2), pl.fields[2].bit_offset);
    try std.testing.expectEqual(@as(u16, 5), pl.fields[3].bit_offset);
    try std.testing.expectEqual(@as(u16, 6), pl.fields[4].bit_offset);

    // Reordered default struct { u8, u64, u8 } -> 16 bytes vs extern struct -> 24 bytes!
    const flds = [_]types.FieldDef{
        .{ .name = .empty, .ty = .u8_ty },
        .{ .name = .empty, .ty = .u64_ty },
        .{ .name = .empty, .ty = .u8_ty },
    };
    const def_td = types.TypeDef{ .id = @fromBackingInt(@intCast(1)), .name = .empty, .kind = .struct_def, .layout = .default, .fields = &flds };
    const ext_td = types.TypeDef{ .id = @fromBackingInt(@intCast(2)), .name = .empty, .kind = .struct_def, .layout = .@"extern", .fields = &flds };
    var dl = try layoutTypeDef(gpa, &arena, &def_td);
    defer dl.deinit(gpa);
    var el = try layoutTypeDef(gpa, &arena, &ext_td);
    defer el.deinit(gpa);
    try std.testing.expectEqual(@as(u32, 16), dl.size_bytes);
    try std.testing.expectEqual(@as(u32, 24), el.size_bytes);

    // ZST capability token (no fields)
    const zst_td = types.TypeDef{ .id = @fromBackingInt(@intCast(3)), .name = .empty, .kind = .struct_def, .is_linear = true, .fields = &.{} };
    var zl = try layoutTypeDef(gpa, &arena, &zst_td);
    defer zl.deinit(gpa);
    try std.testing.expect(zl.is_zst);
    try std.testing.expectEqual(@as(u32, 0), zl.size_bytes);
}
