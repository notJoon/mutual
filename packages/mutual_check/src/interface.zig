const std = @import("std");
const types = @import("mutual_types");
const base = @import("mutual_base");
const Checked = @import("summary_driver.zig").CheckedNirModule;

const header = "# mutual module interface v0.2 (.mti)\n";
const Members = []const []const u8;
const Contract = struct {
    ret: Members,
    flow: Members,
    requires_init: Members = &.{},
    rd: Members,
    wr: Members,
    calls: Members,
    init: Members,
    init_top: bool,
};

const Encoder = struct {
    arena: std.mem.Allocator,
    checked: *const Checked,
    interner: *const base.Interner,

    fn staticName(e: Encoder, id: types.StaticId) []const u8 {
        return e.interner.resolve(e.checked.nir_mod.statics.items[id.index()].name);
    }

    fn slot(e: Encoder, x: types.OriginSlot) ![]const u8 {
        return switch (x) {
            .param => |i| std.fmt.allocPrint(e.arena, "p{d}", .{i}),
            .content => |i| std.fmt.allocPrint(e.arena, "content(p{d})", .{i}),
            .param_deref => |p| blk: {
                var path: std.ArrayList(u8) = .empty;
                try path.print(e.arena, "*p{d}", .{p.param});
                for (p.fields) |i| try path.print(e.arena, ".{d}", .{i});
                break :blk path.items;
            },
            .static_place => |id| std.fmt.allocPrint(e.arena, "@{s}", .{e.staticName(id)}),
        };
    }

    fn globals(e: Encoder, ids: []const types.StaticId) !Members {
        const names = try e.arena.alloc([]const u8, ids.len);
        for (ids, names) |id, *name| name.* = e.staticName(id);
        return names;
    }

    fn contract(e: Encoder, s: *const types.FnSummary) !Contract {
        const ret = try e.arena.alloc([]const u8, s.ret.items.len);
        for (s.ret.items, ret) |x, *v| v.* = try e.slot(x);
        const flow = try e.arena.alloc([]const u8, s.flow.items.len);
        for (s.flow.items, flow) |x, *v| v.* = try std.fmt.allocPrint(e.arena, "{s}->{s}", .{ try e.slot(x.from), try e.slot(x.to) });
        const calls = try e.arena.alloc([]const u8, s.calls.items.len);
        for (s.calls.items, calls) |x, *v| v.* = switch (x) {
            .fn_param => |i| try std.fmt.allocPrint(e.arena, "p{d}", .{i}),
            .trait_method => |m| try std.fmt.allocPrint(e.arena, "{s}::{s}", .{ e.interner.resolve(e.checked.nir_mod.trait_names.get(m.trait_id) orelse return error.UnknownTrait), e.interner.resolve(m.method_name) }),
        };
        const init = try e.arena.alloc([]const u8, s.init.items.len);
        for (s.init.items, init) |x, *v| v.* = switch (x) {
            .late_static => |id| try std.fmt.allocPrint(e.arena, "@{s}", .{e.staticName(id)}),
            .out_param => |i| try std.fmt.allocPrint(e.arena, "*p{d}", .{i}),
        };
        return .{ .ret = ret, .flow = flow, .requires_init = try e.globals(s.requires_init.items), .rd = try e.globals(s.rd.items), .wr = try e.globals(s.wr.items), .calls = calls, .init = init, .init_top = s.init_is_top };
    }
};

pub fn emitInterfaceFile(gpa: std.mem.Allocator, checked: *const Checked, interner: *const base.Interner) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, header);
    for (checked.nir_mod.fns.items, checked.summaries) |f, *s| {
        if (!f.is_pub) continue;
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const e = Encoder{ .arena = arena.allocator(), .checked = checked, .interner = interner };
        const json = try std.json.Stringify.valueAlloc(e.arena, try e.contract(s), .{});
        try out.print(gpa, "pub fn {s} | fx=({c}{c}{c}) | {s}\n", .{ interner.resolve(f.name), @as(u8, if (s.fx.alloc) 'A' else '-'), @as(u8, if (s.fx.panic) 'P' else '-'), @as(u8, if (s.fx.block) 'B' else '-'), json });
    }
    return out.toOwnedSlice(gpa);
}

fn subset(a: Members, b: Members) bool {
    for (a) |value| {
        for (b) |other| {
            if (std.mem.eql(u8, value, other)) break;
        } else return false;
    }
    return true;
}

pub fn checkInterfaceLock(gpa: std.mem.Allocator, checked: *const Checked, interner: *const base.Interner, file: []const u8, diags: *base.DiagnosticBag) !void {
    if (!std.mem.startsWith(u8, file, header)) return error.InvalidInterfaceVersion;
    var lines = std.mem.tokenizeScalar(u8, file[header.len..], '\n');
    while (lines.next()) |line| {
        var cols = std.mem.splitSequence(u8, line, " | ");
        const decl = cols.next() orelse return error.InvalidInterface;
        const fx = cols.next() orelse return error.InvalidInterface;
        const body = cols.next() orelse return error.InvalidInterface;
        if (cols.next() != null or !std.mem.startsWith(u8, decl, "pub fn ") or decl.len == 7 or fx.len != 8 or !std.mem.startsWith(u8, fx, "fx=(") or fx[7] != ')') return error.InvalidInterface;
        for (fx[4..7], "APB") |c, bit| if (c != '-' and c != bit) return error.InvalidInterface;
        const parsed = try std.json.parseFromSlice(Contract, gpa, body, .{});
        defer parsed.deinit();
        const name = decl[7..];
        for (checked.nir_mod.fns.items, checked.summaries) |f, *s| {
            if (!f.is_pub or !std.mem.eql(u8, name, interner.resolve(f.name))) continue;
            var arena = std.heap.ArenaAllocator.init(gpa);
            defer arena.deinit();
            const encoder = Encoder{ .arena = arena.allocator(), .checked = checked, .interner = interner };
            const new = try encoder.contract(s);
            const old = parsed.value;
            var compatible = s.fx.isSubsetOf(.{ .alloc = fx[4] == 'A', .panic = fx[5] == 'P', .block = fx[6] == 'B' });
            for (new.ret) |slot| {
                for (old.ret) |bound| {
                    const path = if (std.mem.startsWith(u8, bound, "p") and std.mem.startsWith(u8, slot, "*p")) slot[1..] else slot;
                    if (std.mem.startsWith(u8, path, bound) and (path.len == bound.len or path[bound.len] == '.')) break;
                } else compatible = false;
            }
            inline for (.{ "flow", "rd", "wr", "calls" }) |field| compatible = compatible and subset(@field(new, field), @field(old, field));
            compatible = compatible and subset(new.requires_init, old.requires_init);
            compatible = compatible and (new.init_top or (!old.init_top and subset(old.init, new.init)));
            if (!compatible) try diags.addError(gpa, .api_breaking_change, f.span, "public function {s} changed its locked contract", .{name});
            break;
        } else try diags.addError(gpa, .api_breaking_change, base.Span.dummy, "locked public function {s} is missing", .{name});
    }
}
