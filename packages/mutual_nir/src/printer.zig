const std = @import("std");
const base = @import("mutual_base");
const ir = @import("ir.zig");

pub fn formatNirModule(gpa: std.mem.Allocator, mod: *const ir.NirModule, interner: *const base.Interner) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    for (mod.statics.items) |st| try out.print(gpa, "static @{s}\n", .{interner.resolve(st.name)});
    for (mod.fns.items) |*f| {
        try out.print(gpa, "fn @{s}(params={d}, origins={d}, blocks={d}) {{\n", .{ interner.resolve(f.name), f.param_count, f.origin_var_count, f.blocks.len });
        for (f.blocks) |b| {
            try out.print(gpa, "  bb{d}:\n", .{b.id.index()});
            for (b.stmts) |s| try out.print(gpa, "    [{d}] {s}\n", .{ s.point, @tagName(s.kind) });
            try out.print(gpa, "    [{d}] term:{s}\n", .{ b.terminator.point, @tagName(b.terminator.kind) });
        }
        try out.appendSlice(gpa, "}\n");
    }
    return out.toOwnedSlice(gpa);
}
