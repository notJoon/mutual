//! Property test of `computeSizeAlign`/`fieldAt` over random generic structs and enums, their
//! parameter appearing bare and nested in arrays, tuples and other generic types:
//! - no field type `fieldAt` returns still contains a type parameter;
//! - a struct instance lays out exactly like the tuple of its substituted field types;
//! - every field sits aligned inside the value, an enum payload after the tag, and no two fields
//!   of one struct or variant overlap; a size is a multiple of its alignment.
const std = @import("std");
const types = @import("mutual_types");
const mono = @import("mono.zig");
const T = types.MonoTypeId;

const Gen = struct {
    gpa: std.mem.Allocator,
    ta: *types.TypeArena,
    rng: std.Random,
    defs: std.ArrayList(types.TypeDefId) = .empty,
    tp: T,

    fn scalar(g: *Gen) !T {
        const bits = [_]u16{ 8, 16, 32, 64 };
        return switch (g.rng.uintLessThan(u8, 6)) {
            0 => .bool_ty,
            1 => .char_ty,
            else => g.ta.addMono(g.gpa, .{ .int_ty = .{ .signed = g.rng.boolean(), .bits = bits[g.rng.uintLessThan(usize, 4)] } }),
        };
    }

    /// A type; with `with_tp` the definition's parameter may appear in it, at any depth.
    fn ty(g: *Gen, d: u32, with_tp: bool) anyerror!T {
        const r = g.rng.uintLessThan(u8, 10);
        if (with_tp and r < 3) return g.tp;
        if (d >= 3 or r < 5) return g.scalar();
        if (r < 7) return g.ta.addMono(g.gpa, .{ .array = .{ .elem = try g.ty(d + 1, with_tp), .len = 1 + g.rng.uintLessThan(u64, 3) } });
        if (r < 9 or g.defs.items.len == 0) return g.ta.addMono(g.gpa, .{ .tuple = try g.ta.dupeSlice(T, &.{ try g.ty(d + 1, with_tp), try g.ty(d + 1, with_tp) }) });
        const def = g.defs.items[g.rng.uintLessThan(usize, g.defs.items.len)];
        return g.ta.addMono(g.gpa, .{ .named = .{ .def = def, .args = try g.ta.dupeSlice(T, &.{try g.ty(d + 1, with_tp)}) } });
    }

    fn fields(g: *Gen, n: usize) ![]const types.FieldDef {
        const fs = try g.gpa.alloc(types.FieldDef, n);
        defer g.gpa.free(fs);
        for (fs) |*f| f.* = .{ .name = .empty, .ty = try g.ty(0, true) };
        return g.ta.dupeSlice(types.FieldDef, fs);
    }
};

/// Checks one struct or variant's fields at `inst`; returns the number of violations.
fn checkFields(ta: *types.TypeArena, gpa: std.mem.Allocator, inst: T, variant: u16, n: usize, first: u32, tuple_out: ?*std.ArrayList(T)) !u32 {
    const whole = mono.computeSizeAlign(ta, inst);
    var bad: u32 = 0;
    var end: u32 = first;
    for (0..n) |i| {
        const fa = (try mono.fieldAt(ta, gpa, inst, variant, @intCast(i))).?;
        if (mono.hasTypeParam(ta, fa.ty)) bad += 1;
        const fs = mono.computeSizeAlign(ta, fa.ty);
        if (fa.offset % fs.align_b != 0 or fa.offset < end or fa.offset + fs.size > whole.size) bad += 1;
        end = fa.offset + fs.size;
        if (tuple_out) |t| try t.append(gpa, fa.ty);
    }
    if (whole.size % whole.align_b != 0) bad += 1;
    return bad;
}

test "layout properties of random generic structs and enums" {
    const gpa = std.testing.allocator;
    var ta = try types.TypeArena.init(gpa);
    defer ta.deinit(gpa);
    var prng = std.Random.DefaultPrng.init(0x5eed);
    var g: Gen = .{ .gpa = gpa, .ta = &ta, .rng = prng.random(), .tp = try ta.addMono(gpa, .{ .type_param = .{ .owner = 1, .index = 0, .name = .empty } }) };
    defer g.defs.deinit(gpa);
    const one_param = try ta.dupeSlice(types.GenericParamDef, &.{.{ .name = .empty }});
    var bad: u32 = 0;
    for (0..300) |round| {
        const is_enum = round % 3 == 2;
        var def: types.TypeDefId = undefined;
        if (is_enum) {
            const vs = try gpa.alloc(types.VariantDef, 1 + g.rng.uintLessThan(usize, 3));
            defer gpa.free(vs);
            for (vs) |*v| v.* = .{ .name = .empty, .fields = try g.fields(g.rng.uintLessThan(usize, 3)) };
            def = try ta.addTypeDef(gpa, .{ .id = undefined, .name = .empty, .kind = .enum_def, .generic_params = one_param, .variants = try ta.dupeSlice(types.VariantDef, vs) });
        } else {
            def = try ta.addTypeDef(gpa, .{ .id = undefined, .name = .empty, .kind = .struct_def, .generic_params = one_param, .fields = try g.fields(1 + g.rng.uintLessThan(usize, 4)) });
        }
        try g.defs.append(gpa, def);
        const td = ta.getTypeDef(def);
        for (0..3) |_| {
            const inst = try ta.addMono(gpa, .{ .named = .{ .def = def, .args = try ta.dupeSlice(T, &.{try g.ty(0, false)}) } });
            if (is_enum) {
                for (td.variants, 0..) |v, vi| bad += try checkFields(&ta, gpa, inst, @intCast(vi), v.fields.len, 4, null);
                continue;
            }
            var tuple: std.ArrayList(T) = .empty;
            defer tuple.deinit(gpa);
            bad += try checkFields(&ta, gpa, inst, 0, td.fields.len, 0, &tuple);
            const whole = mono.computeSizeAlign(&ta, inst);
            const ref = mono.computeSizeAlign(&ta, try ta.addMono(gpa, .{ .tuple = try ta.dupeSlice(T, tuple.items) }));
            if (ref.size != whole.size or ref.align_b != whole.align_b) bad += 1;
        }
    }
    try std.testing.expectEqual(@as(u32, 0), bad);
}
