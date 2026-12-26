const std = @import("std");
const base = @import("mutual_base");
const nir = @import("mutual_nir");

const BitSet = base.BitSet;
const DenseBitMatrix = base.DenseBitMatrix;

pub const LivenessResult = struct {
    live_in: DenseBitMatrix,
    live_out: DenseBitMatrix,
    local_to_view: []?u32,
    view_to_local: []nir.NirLocalId,

    pub fn deinit(self: *LivenessResult, gpa: std.mem.Allocator) void {
        self.live_in.deinit(gpa);
        self.live_out.deinit(gpa);
        gpa.free(self.local_to_view);
        gpa.free(self.view_to_local);
    }

    pub fn viewCount(self: *const LivenessResult) usize {
        return self.view_to_local.len;
    }
};

pub fn analyzeLiveness(gpa: std.mem.Allocator, f: *const nir.NirFn) !LivenessResult {
    const local_to_view = try gpa.alloc(?u32, f.locals.len);
    errdefer gpa.free(local_to_view);
    @memset(local_to_view, null);
    var views: std.ArrayList(nir.NirLocalId) = .empty;
    errdefer views.deinit(gpa);
    for (f.locals, 0..) |l, i| if (l.is_view) {
        local_to_view[i] = @intCast(views.items.len);
        try views.append(gpa, l.id);
    };
    const vc = views.items.len;
    const bc = f.blocks.len;
    var live_in = try DenseBitMatrix.initEmpty(gpa, bc, vc);
    errdefer live_in.deinit(gpa);
    var live_out = try DenseBitMatrix.initEmpty(gpa, bc, vc);
    errdefer live_out.deinit(gpa);
    if (bc == 0 or vc == 0) return .{ .live_in = live_in, .live_out = live_out, .local_to_view = local_to_view, .view_to_local = try views.toOwnedSlice(gpa) };

    const in_wl = try gpa.alloc(bool, bc);
    defer gpa.free(in_wl);
    @memset(in_wl, true);
    var wl: std.ArrayList(usize) = .empty;
    defer wl.deinit(gpa);
    for (0..bc) |bi| try wl.append(gpa, bi);
    var cur = try BitSet.initEmpty(gpa, vc);
    defer cur.deinit(gpa);

    while (wl.items.len > 0) {
        const bi = wl.pop().?;
        in_wl[bi] = false;
        var lo = live_out.rowMut(bi);
        lo.clearAll();
        for (f.succ_csr.slice(bi)) |s| _ = lo.unionWith(live_in.row(s));
        cur.copyFrom(lo);
        stepBlockBackward(f, bi, local_to_view, &cur, null);
        if (!live_in.row(bi).eql(cur)) {
            var li = live_in.rowMut(bi);
            li.copyFrom(cur);
            for (f.pred_csr.slice(bi)) |p| if (!in_wl[p]) {
                in_wl[p] = true;
                try wl.append(gpa, p);
            };
        }
    }
    return .{ .live_in = live_in, .live_out = live_out, .local_to_view = local_to_view, .view_to_local = try views.toOwnedSlice(gpa) };
}

pub fn stepBlockBackward(f: *const nir.NirFn, bi: usize, l2v: []const ?u32, live: *BitSet, after: ?*DenseBitMatrix) void {
    const blk = f.blocks[bi];
    switch (blk.terminator.kind) {
        .branch => |br| markOp(l2v, br.cond, live),
        .switch_int => |sw| markOp(l2v, sw.discr, live),
        .return_val => |rv| if (rv) |op| markOp(l2v, op, live),
        .tail_call => |tc| {
            markCallee(f, l2v, tc.callee, live);
            for (tc.args) |a| markOp(l2v, a, live);
        },
        .goto, .abort => {},
    }
    var i = blk.stmts.len;
    while (i > 0) {
        i -= 1;
        if (after) |matrix| for (l2v, 0..) |v, lid| if (v != null and live.isSet(v.?)) matrix.set(blk.stmts[i].point, lid);
        stepStmtBackward(f, blk.stmts[i], l2v, live);
    }
}

pub fn stepStmtBackward(f: *const nir.NirFn, stmt: nir.Stmt, l2v: []const ?u32, live: *BitSet) void {
    const Ctx = struct {
        l2v: []const ?u32,
        live: *BitSet,
        fn go(c: @This(), op: nir.Operand) void {
            markOp(c.l2v, op, c.live);
        }
    };
    switch (stmt.kind) {
        .assign => |a| {
            if (a.dest.root == .local and a.dest.projs.len == 0) {
                if (l2v[a.dest.root.local.index()]) |vi| live.unset(vi);
            } else markPlace(l2v, a.dest, live);
            a.rvalue.forOperands(Ctx{ .l2v = l2v, .live = live }, Ctx.go);
            switch (a.rvalue) {
                .borrow => |br| markPlace(l2v, br.place, live),
                .reborrow => |rb| {
                    if (l2v[rb.source_view.index()]) |vi| live.set(vi);
                    markPlace(l2v, rb.place, live);
                },
                .mmio_read, .len_of => |p| markPlace(l2v, p, live),
                else => {},
            }
        },
        .activate_two_phase => |lid| if (l2v[lid.index()]) |vi| live.set(vi),
        .call => |c| {
            if (c.dest.root == .local and c.dest.projs.len == 0) if (l2v[c.dest.root.local.index()]) |vi| live.unset(vi);
            markCallee(f, l2v, c.callee, live);
            for (c.args) |a| markOp(l2v, a, live);
        },
        .drop => |dr| if (f.getLocal(dr.local).is_view and f.getLocal(dr.local).has_drop) if (l2v[dr.local.index()]) |vi| live.set(vi),
        .scope_end => |lid| if (f.getLocal(lid).is_view and f.getLocal(lid).has_drop) if (l2v[lid.index()]) |vi| live.set(vi),
        .box_unbox => |bu| {
            if (l2v[bu.dest.index()]) |vi| live.unset(vi);
            if (l2v[bu.src.index()]) |vi| live.set(vi);
        },
        .nop => {},
    }
}

/// Calling a function value uses it: its captured loans must be live at the call.
pub fn markCallee(f: *const nir.NirFn, l2v: []const ?u32, callee: nir.CallCallee, live: *BitSet) void {
    const lid: nir.NirLocalId = switch (callee) {
        .indirect_local => |l| l,
        .indirect_param => |pi| f.param(pi).id,
        .direct, .intrinsic => return,
    };
    if (l2v[lid.index()]) |vi| live.set(vi);
}

fn markPlace(l2v: []const ?u32, place: nir.Place, live: *BitSet) void {
    if (place.root == .local) if (l2v[place.root.local.index()]) |vi| live.set(vi);
}
pub fn markOp(l2v: []const ?u32, op: nir.Operand, live: *BitSet) void {
    if (op.place()) |p| markPlace(l2v, p, live);
}
