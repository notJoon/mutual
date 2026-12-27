const std = @import("std");
const pipeline = @import("pipeline.zig");
const types = pipeline.types;
const CompileUnit = pipeline.CompileUnit;
const ir = pipeline.nir.ir;
const NirFn = pipeline.nir.NirFn;
const Writer = std.Io.Writer;

fn writeSlot(out: *Writer, cu: *const CompileUnit, f: *const NirFn, slot: types.OriginSlot, clause: bool) !void {
    const p = f.param(pipeline.check.origin.slotParam(slot));
    const name = cu.interner.resolve(p.name);
    switch (slot) {
        .param => try out.writeAll(name),
        .content => if (clause) try out.print("*{s}", .{name}) else try out.print("content({s})", .{name}),
        .param_deref => |d| {
            if (d.fields.len == 0 and !clause) try out.writeByte('*');
            try out.writeAll(name);
            const arena = &cu.typed.?.type_arena;
            var cur = ir.ResolvedPlace{ .ty = p.ty };
            for (d.fields) |index| {
                while (arena.autoDerefInner(cur.ty)) |inner| {
                    cur = ir.stepProjection(arena, cur, .deref) orelse break;
                    if (clause and cur.ty != inner) return;
                }
                const m = arena.getMono(cur.ty);
                if (m != .named or index >= arena.getTypeDef(m.named.def).fields.len) {
                    if (!clause) try out.print(".{d}", .{index});
                    break;
                }
                const td = arena.getTypeDef(m.named.def);
                if (clause and !td.visibleInFrom(index, cu.typed.?.getFn(f.id).impl_owner)) break;
                const field = td.fields[index];
                try out.print(".{s}", .{cu.interner.resolve(field.name)});
                cur = ir.stepProjection(arena, cur, .{ .field = .{ .index = index } }) orelse break;
                // A source clause can only name fields visible on the declared field type.
                if (clause and cur.ty != field.ty) break;
            }
            if (d.widened and !clause) try out.writeAll("~");
        },
    }
}

fn writeSummary(out: *Writer, cu: *const CompileUnit, f: *const NirFn, label: []const u8, ret: []const types.RetOrigin, flow: []const types.FlowPair, sum: *const types.FnSummary) !void {
    try out.print("  {s} ret=[", .{label});
    for (ret, 0..) |e, i| {
        if (i != 0) try out.writeAll(", ");
        if (e.component) |c| try out.print("{d}:", .{c});
        if (e.disjoint) try out.writeAll("disjoint ");
        try writeSlot(out, cu, f, e.slot, false);
    }
    try out.writeAll("] flow=[");
    for (flow, 0..) |pair, i| {
        if (i != 0) try out.writeAll(", ");
        try writeSlot(out, cu, f, pair.from, false);
        try out.writeAll(" -> ");
        try writeSlot(out, cu, f, pair.to, false);
    }
    try out.writeAll("] init=[");
    if (sum.init_is_top) try out.writeAll("top");
    for (sum.init.items, 0..) |target, i| {
        if (i != 0) try out.writeAll(", ");
        try out.writeAll(cu.interner.resolve(f.param(target.out_param).name));
    }
    try out.writeAll("]\n");
}

pub fn emit(cu: *const CompileUnit, gpa: std.mem.Allocator, out: *Writer) !void {
    const checked = &cu.checked.?;
    for (checked.nir_mod.fns.items) |*f| {
        if (f.is_closure_body) continue;
        const info = cu.typed.?.getFn(f.id);
        const def = cu.resolved.?.getDef(info.def_id);
        if (info.impl_owner) |id| {
            try out.print("{s}.", .{cu.interner.resolve(cu.typed.?.type_arena.getTypeDef(id).name)});
        } else if (def.parent_def != .none) {
            const parent = cu.resolved.?.getDef(def.parent_def);
            const item = cu.ast.?.items.items[parent.ast_item.index()].kind;
            if (item == .trait_decl) {
                try out.print("trait {s}.", .{cu.interner.resolve(parent.name)});
            } else {
                const im = item.impl_decl;
                const source = cu.source_map.get(f.span.file).?.source;
                const start = cu.ast.?.types.items[im.trait_ref.?.index()].span.start;
                try out.writeAll("instance ");
                var words = std.mem.tokenizeAny(u8, source[start..im.target_end], " \r\n\t");
                while (words.next()) |word| {
                    try out.writeAll(word);
                    if (words.peek() != null) try out.writeByte(' ');
                }
                try out.writeByte('.');
            }
        }
        try out.print("{s}\n", .{cu.interner.resolve(f.name)});
        const sum = checked.summaryOf(f.id);
        if (f.has_body) {
            if (f.is_pub) {
                var body = try pipeline.check.origin.analyzeOrigin(gpa, checked.nir_mod, f, checked.summaries);
                defer body.deinit(gpa);
                try writeSummary(out, cu, f, "body", body.inferred_ret.items, body.inferred_flow.items, sum);
            } else try writeSummary(out, cu, f, "body", sum.ret.items, sum.flow.items, sum);
        }
        const contract = checked.summaryOf(info.trait_method orelse f.id);
        try writeSummary(out, cu, f, "contract", contract.ret.items, contract.flow.items, contract);
    }
}

// Check the actual source edit, including visibility, the body and all callers.
pub fn suggest(cu: *CompileUnit, gpa: std.mem.Allocator, path: []const u8, source: []const u8, code: pipeline.base.DiagCode) !void {
    const checked = &cu.checked.?;
    for (checked.nir_mod.fns.items) |*f| {
        if (!f.is_pub or !f.has_body or !f.ret_is_view) continue;
        const info = cu.typed.?.getFn(f.id);
        const target = cu.typed.?.getFn(info.trait_method orelse f.id);
        if (target.declared_bounds.has_from_clause) continue;
        var body = try pipeline.check.origin.analyzeOrigin(gpa, checked.nir_mod, f, checked.summaries);
        defer body.deinit(gpa);
        if (body.inferred_ret.items.len == 0) continue;
        var buf: Writer.Allocating = .init(gpa);
        defer buf.deinit();
        const signature = &checked.nir_mod.fns.items[target.id.index()];
        for (body.inferred_ret.items, 0..) |e, i| {
            try buf.writer.writeAll(if (i == 0) "from " else ", ");
            try writeSlot(&buf.writer, cu, signature, e.slot, true);
        }
        const clause = buf.written();
        const def = cu.resolved.?.getDef(target.def_id);
        const owner = if (def.parent_def == .none) def else cu.resolved.?.getDef(def.parent_def);
        const decl = switch (cu.ast.?.items.items[owner.ast_item.index()].kind) {
            .fn_decl => |fn_decl| fn_decl,
            .impl_decl => |im| im.methods[def.sub_index],
            .trait_decl => |td| td.methods[def.sub_index],
            else => unreachable,
        };
        const offset = decl.from_offset;
        const edited = try std.mem.concat(gpa, u8, &.{ source[0..offset], " ", clause, " ", source[offset..] });
        defer gpa.free(edited);
        var trial = try CompileUnit.init(gpa);
        defer trial.deinit(gpa);
        try trial.compileSource(gpa, path, edited, .trial);
        if (!trial.diags.hasErrors()) {
            try cu.diags.add(gpa, .note, code, target.span, "consider adding `{s}` to `{s}`", .{ clause, cu.interner.resolve(target.name) });
            return;
        }
    }
}
