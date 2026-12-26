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
const nir = @import("mutual_nir");

test "Borrow checker enforces dangling return and linear consumption at NIR level" {
    const gpa = std.testing.allocator;
    var interner = try base.Interner.init(gpa);
    defer interner.deinit(gpa);
    var mod = nir.NirModule.init(gpa);
    defer mod.deinit(gpa);
    const l0 = nir.Place.local(@fromBackingInt(@intCast(0)));
    const l1 = nir.Place.local(@fromBackingInt(@intCast(1)));
    try mod.fns.append(gpa, .{
        .id = @fromBackingInt(@intCast(0)),
        .name = try interner.intern(gpa, "dangling"),
        .span = base.Span.dummy,
        .has_body = true,
        .ret_is_view = true,
        .origin_var_count = 1,
        .point_count = 4,
        .locals = try gpa.dupe(nir.NirLocal, &.{ .{ .id = @fromBackingInt(@intCast(0)), .name = try interner.intern(gpa, "x"), .ty = .u32_ty, .usage = .copy, .is_view = false }, .{ .id = @fromBackingInt(@intCast(1)), .name = .empty, .ty = .u32_ty, .usage = .copy, .is_view = true, .origin_var = @fromBackingInt(@intCast(0)) } }),
        .blocks = try gpa.dupe(nir.BasicBlock, &.{.{ .id = .entry, .stmts = try gpa.dupe(nir.Stmt, &.{ .{ .point = 0, .kind = .{ .assign = .{ .dest = l0, .rvalue = .{ .use = .{ .constant = .{ .int = 1 } } } } } }, .{ .point = 1, .kind = .{ .assign = .{ .dest = l1, .rvalue = .{ .borrow = .{ .kind = .shared, .place = l0 } }, .ssa_origin = @fromBackingInt(@intCast(0)) } } }, .{ .point = 2, .kind = .{ .scope_end = @fromBackingInt(@intCast(0)) } } }), .terminator = .{ .point = 3, .kind = .{ .return_val = .{ .copy = l1 } } } }}),
        .succ_csr = try base.Csr(u32).empty(gpa, 1),
        .pred_csr = try base.Csr(u32).empty(gpa, 1),
    });
    try mod.fns.append(gpa, .{
        .id = @fromBackingInt(@intCast(1)),
        .name = try interner.intern(gpa, "leak"),
        .span = base.Span.dummy,
        .has_body = true,
        .point_count = 3,
        .locals = try gpa.dupe(nir.NirLocal, &.{.{ .id = @fromBackingInt(@intCast(0)), .name = try interner.intern(gpa, "tok"), .ty = .u32_ty, .usage = .linear, .is_view = false }}),
        .blocks = try gpa.dupe(nir.BasicBlock, &.{.{ .id = .entry, .stmts = try gpa.dupe(nir.Stmt, &.{ .{ .point = 0, .kind = .{ .assign = .{ .dest = l0, .rvalue = .{ .use = .{ .constant = .{ .int = 0 } } } } } }, .{ .point = 1, .kind = .{ .scope_end = @fromBackingInt(@intCast(0)) } } }), .terminator = .{ .point = 2, .kind = .{ .return_val = null } } }}),
        .succ_csr = try base.Csr(u32).empty(gpa, 1),
        .pred_csr = try base.Csr(u32).empty(gpa, 1),
    });
    mod.call_graph_csr = try base.Csr(u32).empty(gpa, 2);
    var diags: base.DiagnosticBag = .{};
    defer diags.deinit(gpa);
    var checked = try checkModule(gpa, &mod, &interner, &diags);
    defer checked.deinit(gpa);
    try std.testing.expect(diags.hasCode(.dangling_return_view) and diags.hasCode(.linear_not_consumed));
}
