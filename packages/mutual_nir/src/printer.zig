const std = @import("std");
const base = @import("mutual_base");
const ir = @import("ir.zig");

const Interner = base.Interner;

pub fn formatNirModule(gpa: std.mem.Allocator, mod: *const ir.NirModule, interner: *const Interner) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);

    for (mod.statics.items) |st| {
        const kind = if (st.is_late) "late static" else if (st.is_mut) "static mut" else "static";
        const line = try std.fmt.allocPrint(gpa, "{s} @{s}\n", .{ kind, interner.resolve(st.name) });
        defer gpa.free(line);
        try out.appendSlice(gpa, line);
    }

    for (mod.fns.items) |*f| {
        const hdr = try std.fmt.allocPrint(gpa, "fn @{s}(params={d}, origins={d}, blocks={d}) {{\n", .{
            interner.resolve(f.name),
            f.param_count,
            f.origin_var_count,
            f.blocks.len,
        });
        defer gpa.free(hdr);
        try out.appendSlice(gpa, hdr);

        for (f.blocks) |b| {
            const bh = try std.fmt.allocPrint(gpa, "  bb{d}:\n", .{b.id.index()});
            defer gpa.free(bh);
            try out.appendSlice(gpa, bh);
            for (b.stmts) |s| {
                const sl = try std.fmt.allocPrint(gpa, "    [{d}] {s}\n", .{ s.point, @tagName(s.kind) });
                defer gpa.free(sl);
                try out.appendSlice(gpa, sl);
            }
            const tl = try std.fmt.allocPrint(gpa, "    [{d}] term:{s}\n", .{ b.terminator.point, @tagName(b.terminator.kind) });
            defer gpa.free(tl);
            try out.appendSlice(gpa, tl);
        }
        try out.appendSlice(gpa, "}\n");
    }
    return out.toOwnedSlice(gpa);
}
