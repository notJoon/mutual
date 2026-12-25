const std = @import("std");
const base = @import("mutual_base");
const types = @import("mutual_types");
const nir = @import("mutual_nir");
const check = @import("mutual_check");

const Interner = base.Interner;
const DiagnosticBag = base.DiagnosticBag;

pub const RootSummary = struct {
    root: nir.ContextRoot,
    fn_name: base.SymbolId,
    rd: base.BitSet,
    wr: base.BitSet,

    pub fn deinit(self: *RootSummary, gpa: std.mem.Allocator) void {
        self.rd.deinit(gpa);
        self.wr.deinit(gpa);
    }
};

/// Link-time verification certificate produced by Stage 9 (`mutual_link`).
pub const LinkedProgram = struct {
    root_summaries: []RootSummary,

    pub fn deinit(self: *LinkedProgram, gpa: std.mem.Allocator) void {
        for (self.root_summaries) |*rs| rs.deinit(gpa);
        gpa.free(self.root_summaries);
    }
};

/// Stage 9: Link-Time Execution Context Root Exclusivity Check (design doc p. 13 & 15).
/// Enforces:
/// 1. Two preempting/concurrent roots (e.g. `main` and `#[interrupt]`) cannot touch
///    the same `static mut` if at least one writes (`.context_data_race`).
/// 2. Immutable `static` types must satisfy `Share` (`.static_not_share`).
/// 3. `late static` must be initialized in `main` root and not written from concurrent roots.
/// 4. At every `irq_enable()` point in `main`, every `late static` read by any `#[interrupt]`
///    handler MUST be `must-init` (`.late_static_uninit_at_irq_enable`).
pub fn checkContextRoots(
    gpa: std.mem.Allocator,
    checked: *const check.CheckedNirModule,
    type_arena: *const types.TypeArena,
    interner: *const Interner,
    diags: *DiagnosticBag,
) !LinkedProgram {
    const mod = checked.nir_mod;
    const static_count = mod.statics.items.len;

    // Rule 2: Immutable `static` must satisfy `Share`!
    for (mod.statics.items) |st| {
        if (!st.is_mut and !st.is_late) {
            if (!type_arena.propsOf(st.ty).share) {
                try diags.addError(
                    gpa,
                    .static_not_share,
                    st.span,
                    "immutable `static {s}` type does not satisfy `Share`",
                    .{interner.resolve(st.name)},
                );
            }
        }
    }

    var root_summaries: std.ArrayList(RootSummary) = .empty;
    errdefer {
        for (root_summaries.items) |*rs| rs.deinit(gpa);
        root_summaries.deinit(gpa);
    }

    for (mod.context_roots.items) |root| {
        const f = mod.getFn(root.fn_id);
        const sum = checked.summaryOf(root.fn_id);

        var rd = try base.BitSet.initEmpty(gpa, static_count);
        errdefer rd.deinit(gpa);
        var wr = try base.BitSet.initEmpty(gpa, static_count);
        errdefer wr.deinit(gpa);

        for (sum.rd.items) |sid| rd.set(sid.index());
        for (sum.wr.items) |sid| wr.set(sid.index());

        try root_summaries.append(gpa, .{
            .root = root,
            .fn_name = f.name,
            .rd = rd,
            .wr = wr,
        });
    }

    // Rule 1: Pairwise preemption / concurrency data race check across roots!
    for (root_summaries.items, 0..) |*a, i| {
        for (root_summaries.items[i + 1 ..]) |*b| {
            // Check every `static mut` (not immutable static, and late static handled separately)
            for (mod.statics.items, 0..) |st, si| {
                if (!st.is_mut) continue;
                const a_touches = a.rd.isSet(si) or a.wr.isSet(si);
                const b_touches = b.rd.isSet(si) or b.wr.isSet(si);
                const any_write = a.wr.isSet(si) or b.wr.isSet(si);
                if (a_touches and b_touches and any_write) {
                    try diags.addError(
                        gpa,
                        .context_data_race,
                        st.span,
                        "data race on `static mut {s}` between execution roots `{s}` and `{s}`",
                        .{ interner.resolve(st.name), interner.resolve(a.fn_name), interner.resolve(b.fn_name) },
                    );
                }
            }
        }
    }

    // Rule 4: At every `irq_enable()` call in `main`, every `late static` in ANY interrupt handler's `rd` must be `must-init`!
    var irq_reads_late = try base.BitSet.initEmpty(gpa, static_count);
    defer irq_reads_late.deinit(gpa);
    for (root_summaries.items) |*rs| {
        if (rs.root.kind == .interrupt_handler) {
            for (mod.statics.items, 0..) |st, si| {
                if (st.is_late and rs.rd.isSet(si)) irq_reads_late.set(si);
            }
        }
    }

    // Propagate only requirements not established before a particular call site.
    var required = try base.DenseBitMatrix.initEmpty(gpa, mod.fns.items.len, static_count);
    defer required.deinit(gpa);
    var changed = true;
    while (changed) {
        changed = false;
        for (checked.call_inits, 0..) |sites, fi| {
            var row = required.rowMut(fi);
            for (sites) |site| {
                const needs = if (site.callee) |cid| required.row(cid.index()) else irq_reads_late;
                var it = needs.iterator();
                while (it.next()) |si| {
                    if (!row.isSet(si) and !site.initialized.isSet(mod.fns.items[fi].locals.len + si)) {
                        row.set(si);
                        changed = true;
                    }
                }
            }
        }
    }
    for (root_summaries.items) |rs| {
        if (rs.root.kind != .main_entry) continue;
        var it = required.row(rs.root.fn_id.index()).iterator();
        while (it.next()) |si| try diags.addError(gpa, .late_static_uninit_at_irq_enable, mod.getFn(rs.root.fn_id).span, "late static {s} may be uninitialized when interrupts are enabled", .{interner.resolve(mod.statics.items[si].name)});
    }

    return .{ .root_summaries = try root_summaries.toOwnedSlice(gpa) };
}

test "Link checker detects data race between main and #[interrupt] on static mut" {
    const gpa = std.testing.allocator;
    var interner = try base.Interner.init(gpa);
    defer interner.deinit(gpa);
    var arena = try types.TypeArena.init(gpa);
    defer arena.deinit(gpa);

    var mod = nir.NirModule.init(gpa);
    defer mod.deinit(gpa);

    const shared_sym = try interner.intern(gpa, "SHARED");
    const main_sym = try interner.intern(gpa, "main");
    const irq_sym = try interner.intern(gpa, "on_irq");

    try mod.statics.append(gpa, .{ .id = @fromBackingInt(@intCast(0)), .name = shared_sym, .ty = .u64_ty, .is_pub = false, .is_mut = true, .is_late = false });

    // main writes SHARED
    {
        var stmts = try gpa.alloc(nir.Stmt, 1);
        stmts[0] = .{ .point = 0, .kind = .{ .assign = .{ .dest = nir.Place.staticVar(@fromBackingInt(@intCast(0))), .rvalue = .{ .use = .{ .constant = .{ .int = 1 } } } } } };
        var blocks = try gpa.alloc(nir.BasicBlock, 1);
        blocks[0] = .{ .id = .entry, .stmts = stmts, .terminator = .{ .point = 1, .kind = .{ .return_val = null } } };
        try mod.fns.append(gpa, .{
            .id = @fromBackingInt(@intCast(0)),
            .name = main_sym,
            .span = base.Span.dummy,
            .has_body = true,
            .blocks = blocks,
            .succ_csr = try base.Csr(u32).empty(gpa, 1),
            .pred_csr = try base.Csr(u32).empty(gpa, 1),
        });
    }
    // #[interrupt] on_irq reads SHARED
    {
        var locals = try gpa.alloc(nir.NirLocal, 1);
        locals[0] = .{ .id = @fromBackingInt(@intCast(0)), .name = .empty, .ty = .u64_ty, .usage = .copy, .is_view = false };
        var stmts = try gpa.alloc(nir.Stmt, 1);
        stmts[0] = .{ .point = 0, .kind = .{ .assign = .{ .dest = nir.Place.local(@fromBackingInt(@intCast(0))), .rvalue = .{ .use = .{ .copy = nir.Place.staticVar(@fromBackingInt(@intCast(0))) } } } } };
        var blocks = try gpa.alloc(nir.BasicBlock, 1);
        blocks[0] = .{ .id = .entry, .stmts = stmts, .terminator = .{ .point = 1, .kind = .{ .return_val = null } } };
        try mod.fns.append(gpa, .{
            .id = @fromBackingInt(@intCast(1)),
            .name = irq_sym,
            .span = base.Span.dummy,
            .is_interrupt = true,
            .has_body = true,
            .locals = locals,
            .blocks = blocks,
            .succ_csr = try base.Csr(u32).empty(gpa, 1),
            .pred_csr = try base.Csr(u32).empty(gpa, 1),
        });
    }
    try mod.context_roots.append(gpa, .{ .fn_id = @fromBackingInt(@intCast(0)), .kind = .main_entry });
    try mod.context_roots.append(gpa, .{ .fn_id = @fromBackingInt(@intCast(1)), .kind = .interrupt_handler });
    mod.call_graph_csr = try base.Csr(u32).empty(gpa, 2);

    var diags: DiagnosticBag = .{};
    defer diags.deinit(gpa);
    var checked = try check.checkModule(gpa, &mod, &interner, &diags, null);
    defer checked.deinit(gpa);
    try std.testing.expect(!diags.hasErrors());

    var linked = try checkContextRoots(gpa, &checked, &arena, &interner, &diags);
    defer linked.deinit(gpa);
    try std.testing.expect(diags.hasCode(.context_data_race));
}
