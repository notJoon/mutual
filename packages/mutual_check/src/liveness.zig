const std = @import("std");
const base = @import("mutual_base");
const nir = @import("mutual_nir");

const BitSet = base.BitSet;
const DenseBitMatrix = base.DenseBitMatrix;

pub const LivenessResult = struct {
    /// Block x ViewVar dense bit matrix at block entry (design doc p. 8)
    live_in: DenseBitMatrix,
    /// Block x ViewVar dense bit matrix at block exit
    live_out: DenseBitMatrix,
    /// Map local_id -> compact view var index (or null if not a view local)
    local_to_view: []?u32,
    /// Map view var index -> NirLocalId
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

/// Backward View Liveness Analysis (design doc p. 9).
/// Reverse RPO worklist over `Block x ViewVar` dense bit matrix.
/// View locals with destructors (`has_drop`, e.g. lock guards) treat drop/scope_end as a use!
pub fn analyzeLiveness(gpa: std.mem.Allocator, f: *const nir.NirFn) !LivenessResult {
    const local_to_view = try gpa.alloc(?u32, f.locals.len);
    errdefer gpa.free(local_to_view);
    @memset(local_to_view, null);

    var view_locals: std.ArrayList(nir.NirLocalId) = .empty;
    errdefer view_locals.deinit(gpa);

    for (f.locals, 0..) |l, i| {
        if (l.is_view) {
            local_to_view[i] = @intCast(view_locals.items.len);
            try view_locals.append(gpa, l.id);
        }
    }

    const view_count = view_locals.items.len;
    const block_count = f.blocks.len;

    var live_in = try DenseBitMatrix.initEmpty(gpa, block_count, view_count);
    errdefer live_in.deinit(gpa);
    var live_out = try DenseBitMatrix.initEmpty(gpa, block_count, view_count);
    errdefer live_out.deinit(gpa);

    if (block_count == 0 or view_count == 0) {
        return .{
            .live_in = live_in,
            .live_out = live_out,
            .local_to_view = local_to_view,
            .view_to_local = try view_locals.toOwnedSlice(gpa),
        };
    }

    // Reverse RPO worklist convergence
    var in_worklist = try gpa.alloc(bool, block_count);
    defer gpa.free(in_worklist);
    @memset(in_worklist, true);

    var worklist: std.ArrayList(usize) = .empty;
    defer worklist.deinit(gpa);
    // Push in RPO order so pop() yields Reverse RPO (last block first!)
    for (0..block_count) |bi| try worklist.append(gpa, bi);

    var cur = try BitSet.initEmpty(gpa, view_count);
    defer cur.deinit(gpa);
    var old_in = try BitSet.initEmpty(gpa, view_count);
    defer old_in.deinit(gpa);

    while (worklist.items.len > 0) {
        const bi = worklist.pop().?;
        in_worklist[bi] = false;

        // live_out[bi] = Union_{s in succ(bi)} live_in[s]
        var lo = live_out.rowMut(bi);
        lo.clearAll();
        for (f.succ_csr.slice(bi)) |succ| {
            _ = lo.unionWith(live_in.row(succ));
        }

        cur.copyFrom(lo);
        stepBlockBackward(f, bi, local_to_view, &cur, null);

        old_in.copyFrom(live_in.row(bi));
        if (!old_in.eql(cur)) {
            var li = live_in.rowMut(bi);
            li.copyFrom(cur);
            for (f.pred_csr.slice(bi)) |pred| {
                if (!in_worklist[pred]) {
                    in_worklist[pred] = true;
                    try worklist.append(gpa, pred);
                }
            }
        }
    }

    return .{
        .live_in = live_in,
        .live_out = live_out,
        .local_to_view = local_to_view,
        .view_to_local = try view_locals.toOwnedSlice(gpa),
    };
}

pub fn stepBlockBackward(f: *const nir.NirFn, bi: usize, local_to_view: []const ?u32, live: *BitSet, after: ?*DenseBitMatrix) void {
    const blk = f.blocks[bi];
    // Terminator uses
    switch (blk.terminator.kind) {
        .branch => |br| markOperandUse(local_to_view, br.cond, live),
        .switch_int => |sw| markOperandUse(local_to_view, sw.discr, live),
        .return_val => |rv| if (rv) |op| markOperandUse(local_to_view, op, live),
        .tail_call => |tc| {
            for (tc.args) |a| markOperandUse(local_to_view, a, live);
        },
        .goto, .abort => {},
    }

    // Statements backward
    var i = blk.stmts.len;
    while (i > 0) {
        i -= 1;
        if (after) |matrix| {
            for (local_to_view, 0..) |view, lid| {
                if (view != null and live.isSet(view.?)) matrix.set(blk.stmts[i].point, lid);
            }
        }
        stepStmtBackward(f, blk.stmts[i], local_to_view, live);
    }
}

pub fn stepStmtBackward(f: *const nir.NirFn, stmt: nir.Stmt, local_to_view: []const ?u32, live: *BitSet) void {
    switch (stmt.kind) {
        .assign => |a| {
            // Def kills target view local if direct assignment `v = ...`
            if (a.dest.root == .local and a.dest.projs.len == 0) {
                if (local_to_view[a.dest.root.local.index()]) |vi| live.unset(vi);
            } else {
                // Writing through `*v = ...` USES `v`!
                markPlaceUse(local_to_view, a.dest, live);
            }
            // Rvalue uses
            switch (a.rvalue) {
                .use => |op| markOperandUse(local_to_view, op, live),
                .binary => |b| {
                    markOperandUse(local_to_view, b.lhs, live);
                    markOperandUse(local_to_view, b.rhs, live);
                },
                .unary => |u| markOperandUse(local_to_view, u.operand, live),
                .borrow => |br| markPlaceUse(local_to_view, br.place, live),
                .reborrow => |rb| {
                    if (local_to_view[rb.source_view.index()]) |vi| live.set(vi);
                    markPlaceUse(local_to_view, rb.place, live);
                },
                .aggregate => |ag| for (ag.fields) |op| markOperandUse(local_to_view, op, live),
                .box_new => |bn| markOperandUse(local_to_view, bn.inner, live),
                .mmio_read, .len_of => |p| markPlaceUse(local_to_view, p, live),
            }
        },
        .activate_two_phase => |lid| {
            if (local_to_view[lid.index()]) |vi| live.set(vi);
        },
        .call => |c| {
            if (c.dest.root == .local and c.dest.projs.len == 0) {
                if (local_to_view[c.dest.root.local.index()]) |vi| live.unset(vi);
            }
            if (c.callee == .indirect_local) {
                if (local_to_view[c.callee.indirect_local.index()]) |vi| live.set(vi);
            }
            for (c.args) |a| markOperandUse(local_to_view, a, live);
        },
        .drop => |dr| {
            // View type with destructor (lock guard): drop is a USE (design doc p. 9)!
            const l = f.getLocal(dr.local);
            if (l.is_view and l.has_drop) {
                if (local_to_view[dr.local.index()]) |vi| live.set(vi);
            }
        },
        .scope_end => |lid| {
            const l = f.getLocal(lid);
            if (l.is_view and l.has_drop) {
                if (local_to_view[lid.index()]) |vi| live.set(vi);
            }
        },
        .box_unbox => |bu| {
            if (local_to_view[bu.dest.index()]) |vi| live.unset(vi);
            if (local_to_view[bu.src.index()]) |vi| live.set(vi);
        },
        .nop => {},
    }
}

fn markPlaceUse(local_to_view: []const ?u32, place: nir.Place, live: *BitSet) void {
    if (place.root == .local) {
        if (local_to_view[place.root.local.index()]) |vi| live.set(vi);
    }
}

fn markOperandUse(local_to_view: []const ?u32, op: nir.Operand, live: *BitSet) void {
    switch (op) {
        .constant => {},
        .copy, .move => |p| markPlaceUse(local_to_view, p, live),
    }
}
