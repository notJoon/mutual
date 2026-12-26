pub const init = @import("init.zig");
pub const origin = @import("origin.zig");
pub const liveness = @import("liveness.zig");
pub const conflict = @import("conflict.zig");
pub const summary_driver = @import("summary_driver.zig");

pub const DropStrategy = init.DropStrategy;
pub const DropDecision = init.DropDecision;
pub const Loan = origin.Loan;
pub const CellReuseSite = summary_driver.CellReuseSite;
pub const CheckedNirModule = summary_driver.CheckedNirModule;
pub const checkModule = summary_driver.checkModule;

const std = @import("std");
const base = @import("mutual_base");
const types = @import("mutual_types");
const nir = @import("mutual_nir");

test "Borrow checker enforces dangling return and linear consumption at NIR level" {
    const gpa = std.testing.allocator;
    var interner = try base.Interner.init(gpa);
    defer interner.deinit(gpa);

    var mod = nir.NirModule.init(gpa);
    defer mod.deinit(gpa);

    const x_sym = try interner.intern(gpa, "x");
    const tok_sym = try interner.intern(gpa, "tok");
    const dangling_sym = try interner.intern(gpa, "dangling");
    const leak_sym = try interner.intern(gpa, "leak");

    // fn 0: dangling() -> &u32 { x = 1; r = &x; scope_end(x); return r; }
    {
        var locals = try gpa.alloc(nir.NirLocal, 2);
        locals[0] = .{ .id = @enumFromInt(0), .name = x_sym, .ty = .u32_ty, .usage = .copy, .is_view = false };
        locals[1] = .{ .id = @enumFromInt(1), .name = .empty, .ty = .u32_ty, .usage = .copy, .is_view = true, .origin_var = @enumFromInt(0) };
        var stmts = try gpa.alloc(nir.Stmt, 3);
        stmts[0] = .{ .point = 0, .kind = .{ .assign = .{ .dest = nir.Place.local(@enumFromInt(0)), .rvalue = .{ .use = .{ .constant = .{ .int = 1 } } } } } };
        stmts[1] = .{ .point = 1, .kind = .{ .assign = .{
            .dest = nir.Place.local(@enumFromInt(1)),
            .rvalue = .{ .borrow = .{ .kind = .shared, .place = nir.Place.local(@enumFromInt(0)) } },
            .ssa_origin = @enumFromInt(0),
        } } };
        stmts[2] = .{ .point = 2, .kind = .{ .scope_end = @enumFromInt(0) } };
        var blocks = try gpa.alloc(nir.BasicBlock, 1);
        blocks[0] = .{
            .id = .entry,
            .stmts = stmts,
            .terminator = .{ .point = 3, .kind = .{ .return_val = .{ .copy = nir.Place.local(@enumFromInt(1)) } } },
        };
        try mod.fns.append(gpa, .{
            .id = @enumFromInt(0),
            .name = dangling_sym,
            .span = base.Span.dummy,
            .has_body = true,
            .ret_is_view = true,
            .locals = locals,
            .blocks = blocks,
            .succ_csr = try base.Csr(u32).empty(gpa, 1),
            .pred_csr = try base.Csr(u32).empty(gpa, 1),
            .origin_var_count = 1,
            .point_count = 4,
        });
    }

    // fn 1: leak() { tok = ...; scope_end(tok); } with linear tok
    {
        var locals = try gpa.alloc(nir.NirLocal, 1);
        locals[0] = .{ .id = @enumFromInt(0), .name = tok_sym, .ty = .u32_ty, .usage = .linear, .is_view = false };
        var stmts = try gpa.alloc(nir.Stmt, 2);
        stmts[0] = .{ .point = 0, .kind = .{ .assign = .{ .dest = nir.Place.local(@enumFromInt(0)), .rvalue = .{ .use = .{ .constant = .{ .int = 0 } } } } } };
        stmts[1] = .{ .point = 1, .kind = .{ .scope_end = @enumFromInt(0) } };
        var blocks = try gpa.alloc(nir.BasicBlock, 1);
        blocks[0] = .{
            .id = .entry,
            .stmts = stmts,
            .terminator = .{ .point = 2, .kind = .{ .return_val = null } },
        };
        try mod.fns.append(gpa, .{
            .id = @enumFromInt(1),
            .name = leak_sym,
            .span = base.Span.dummy,
            .has_body = true,
            .locals = locals,
            .blocks = blocks,
            .succ_csr = try base.Csr(u32).empty(gpa, 1),
            .pred_csr = try base.Csr(u32).empty(gpa, 1),
            .point_count = 3,
        });
    }

    mod.call_graph_csr = try base.Csr(u32).empty(gpa, 2);

    var diags: base.DiagnosticBag = .{};
    defer diags.deinit(gpa);

    var checked = try checkModule(gpa, &mod, &interner, &diags);
    defer checked.deinit(gpa);

    try std.testing.expect(diags.hasCode(.dangling_return_view));
    try std.testing.expect(diags.hasCode(.linear_not_consumed));
}
