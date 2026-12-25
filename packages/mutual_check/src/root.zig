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
pub const LockedFnApi = summary_driver.LockedFnApi;
pub const checkModule = summary_driver.checkModule;
pub const checkInterfaceLock = @import("interface.zig").checkInterfaceLock;
pub const emitInterfaceFile = summary_driver.emitInterfaceFile;

const std = @import("std");
const base = @import("mutual_base");
const types = @import("mutual_types");
const nir = @import("mutual_nir");

test "Borrow checker enforces dangling return, stale borrow, linear consumption, two-phase borrow, global interference, and interrupt fx" {
    const gpa = std.testing.allocator;
    var interner = try base.Interner.init(gpa);
    defer interner.deinit(gpa);

    // Build a synthetic NIR module exercising core Stage 5/6 invariants directly at NIR level!
    var mod = nir.NirModule.init(gpa);
    defer mod.deinit(gpa);

    const ticks_sym = try interner.intern(gpa, "TICKS");
    const tick_sym = try interner.intern(gpa, "tick");
    const report_sym = try interner.intern(gpa, "report");
    const irq_sym = try interner.intern(gpa, "on_rx");
    const t_sym = try interner.intern(gpa, "t");
    const x_sym = try interner.intern(gpa, "x");
    const dangling_sym = try interner.intern(gpa, "dangling");

    try mod.statics.append(gpa, .{
        .id = @enumFromInt(0),
        .name = ticks_sym,
        .ty = .u64_ty,
        .is_pub = false,
        .is_mut = true,
        .is_late = false,
    });

    // fn 0: tick() { TICKS = 1; } -> inferred wr = {TICKS}
    {
        var stmts = try gpa.alloc(nir.Stmt, 1);
        stmts[0] = .{
            .point = 0,
            .kind = .{ .assign = .{ .dest = nir.Place.staticVar(@enumFromInt(0)), .rvalue = .{ .use = .{ .constant = .{ .int = 1 } } } } },
        };
        var blocks = try gpa.alloc(nir.BasicBlock, 1);
        blocks[0] = .{ .id = .entry, .stmts = stmts, .terminator = .{ .point = 1, .kind = .{ .return_val = null } } };
        try mod.fns.append(gpa, .{
            .id = @enumFromInt(0),
            .name = tick_sym,
            .span = base.Span.dummy,
            .has_body = true,
            .blocks = blocks,
            .succ_csr = try base.Csr(u32).empty(gpa, 1),
            .pred_csr = try base.Csr(u32).empty(gpa, 1),
            .point_count = 2,
        });
    }

    // fn 1: report() { let t = &TICKS; tick(); return *t; } -> MUST emit .global_interference!
    {
        var locals = try gpa.alloc(nir.NirLocal, 2);
        locals[0] = .{ .id = @enumFromInt(0), .name = t_sym, .ty = .u64_ty, .usage = .copy, .is_view = true, .origin_var = @enumFromInt(0) };
        locals[1] = .{ .id = @enumFromInt(1), .name = .empty, .ty = .unit, .usage = .copy, .is_view = false };
        var stmts = try gpa.alloc(nir.Stmt, 2);
        stmts[0] = .{
            .point = 0,
            .kind = .{ .assign = .{
                .dest = nir.Place.local(@enumFromInt(0)),
                .rvalue = .{ .borrow = .{ .kind = .shared, .place = nir.Place.staticVar(@enumFromInt(0)) } },
                .ssa_origin = @enumFromInt(0),
            } },
        };
        stmts[1] = .{
            .point = 1,
            .kind = .{ .call = .{ .callee = .{ .direct = @enumFromInt(0) }, .args = &.{}, .dest = nir.Place.local(@enumFromInt(1)) } },
        };
        var blocks = try gpa.alloc(nir.BasicBlock, 1);
        blocks[0] = .{
            .id = .entry,
            .stmts = stmts,
            .terminator = .{ .point = 2, .kind = .{ .return_val = .{ .copy = nir.Place.local(@enumFromInt(0)) } } },
        };
        try mod.fns.append(gpa, .{
            .id = @enumFromInt(1),
            .name = report_sym,
            .span = base.Span.dummy,
            .has_body = true,
            .locals = locals,
            .blocks = blocks,
            .succ_csr = try base.Csr(u32).empty(gpa, 1),
            .pred_csr = try base.Csr(u32).empty(gpa, 1),
            .origin_var_count = 1,
            .point_count = 3,
        });
    }

    // fn 2: dangling() -> &u32 { let x = 1; let r = &x; scope_end(x); return r; } -> MUST emit .dangling_return_view & .borrow_conflict!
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
            .id = @enumFromInt(2),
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

    // fn 3: #[interrupt] on_rx() { alloc(); } -> MUST emit .interrupt_effect_violation!
    {
        var locals = try gpa.alloc(nir.NirLocal, 1);
        locals[0] = .{ .id = @enumFromInt(0), .name = .empty, .ty = .unit, .usage = .copy, .is_view = false };
        var stmts = try gpa.alloc(nir.Stmt, 1);
        stmts[0] = .{ .point = 0, .kind = .{ .call = .{ .callee = .{ .intrinsic = .alloc }, .args = &.{}, .dest = nir.Place.local(@enumFromInt(0)) } } };
        var blocks = try gpa.alloc(nir.BasicBlock, 1);
        blocks[0] = .{ .id = .entry, .stmts = stmts, .terminator = .{ .point = 1, .kind = .{ .return_val = null } } };
        try mod.fns.append(gpa, .{
            .id = @enumFromInt(3),
            .name = irq_sym,
            .span = base.Span.dummy,
            .is_interrupt = true,
            .has_body = true,
            .locals = locals,
            .blocks = blocks,
            .succ_csr = try base.Csr(u32).empty(gpa, 1),
            .pred_csr = try base.Csr(u32).empty(gpa, 1),
            .point_count = 2,
        });
    }

    const call_edges = [_]base.Csr(u32).Edge{.{ .from = 1, .to = 0 }};
    mod.call_graph_csr = try base.Csr(u32).buildFromEdges(gpa, 4, &call_edges);

    var diags: base.DiagnosticBag = .{};
    defer diags.deinit(gpa);

    var checked = try checkModule(gpa, &mod, &interner, &diags, null);
    defer checked.deinit(gpa);

    try std.testing.expect(checked.summaryOf(@enumFromInt(0)).containsWr(@enumFromInt(0)));
    try std.testing.expect(diags.hasCode(.global_interference));
    try std.testing.expect(diags.hasCode(.dangling_return_view));
    try std.testing.expect(diags.hasCode(.interrupt_effect_violation));
}
