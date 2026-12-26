const std = @import("std");
const base = @import("mutual_base");
const types = @import("mutual_types");
const nir = @import("mutual_nir");

pub const InterpError = error{
    DynamicAliasViolation,
    DynamicUseAfterFree,
    DynamicUninitializedRead,
    DynamicLinearLeak,
    DynamicTrapAbort,
    FuelExhausted,
    UnsupportedOperation,
    OutOfMemory,
};

pub const MemAddr = struct {
    frame_id: u32, // 0 = global static, >0 = stack frame or heap alloc
    slot: u32,
    fields: []const u16 = &.{},

    pub fn overlaps(a: MemAddr, b: MemAddr) bool {
        const n = @min(a.fields.len, b.fields.len);
        return a.frame_id == b.frame_id and a.slot == b.slot and std.mem.eql(u16, a.fields[0..n], b.fields[0..n]);
    }
};

pub const BorrowTag = struct {
    target: MemAddr,
    kind: nir.BorrowKind,
    expired_target: bool = false,
    parent: ?u32 = null,
    reserved: bool = false,
    active: bool, // false while two-phase reserved
    owner_frame: u32,
    owner_local: u32,
};

pub const Value = union(enum) {
    uninit,
    unit,
    int: u64,
    bool_val: bool,
    ref_val: struct {
        target: MemAddr,
        kind: nir.BorrowKind,
        borrow_id: u32,
    },
    box_ptr: u32, // heap slot index
    aggregate: struct {
        variant: u16,
        fields: []Value,
    },

    fn holdsBorrow(self: Value, id: usize) bool {
        if (self == .ref_val) return self.ref_val.borrow_id == id;
        if (self == .aggregate) {
            for (self.aggregate.fields) |field| if (field.holdsBorrow(id)) return true;
        }
        return false;
    }
};

const Frame = struct {
    id: u32,
    fn_id: types.FnId,
    slots: []Value,
    alive: bool = true,
};

/// Reference NIR Interpreter with Dynamic Aliasing Checks & Fuel Limit (design doc p. 13 & 16).
/// Any dynamic aliasing / UAF / uninit / linear leak error on a statically checked program
/// indicates a soundness bug in `mutual_check`!
pub const Interpreter = struct {
    gpa: std.mem.Allocator,
    mod: *const nir.NirModule,
    fuel: u64,
    statics: []Value = &.{},
    frames: std.ArrayList(Frame) = .empty,
    heap: std.ArrayList(Value) = .empty,
    borrows: std.ArrayList(BorrowTag) = .empty,
    next_frame_id: u32 = 1,
    live_after: []const base.DenseBitMatrix = &.{},
    val_arena: std.heap.ArenaAllocator,

    pub fn init(gpa: std.mem.Allocator, mod: *const nir.NirModule, fuel: u64) !Interpreter {
        var self = Interpreter{
            .gpa = gpa,
            .mod = mod,
            .fuel = fuel,
            .val_arena = std.heap.ArenaAllocator.init(gpa),
        };
        errdefer self.deinit();

        self.statics = try gpa.alloc(Value, mod.statics.items.len);
        for (mod.statics.items, 0..) |st, i| {
            self.statics[i] = if (st.is_late) .uninit else constToValue(st.init_val);
        }
        return self;
    }

    pub fn deinit(self: *Interpreter) void {
        for (self.frames.items) |fr| self.gpa.free(fr.slots);
        self.frames.deinit(self.gpa);
        if (self.statics.len > 0) self.gpa.free(self.statics);
        self.heap.deinit(self.gpa);
        self.borrows.deinit(self.gpa);
        self.val_arena.deinit();
    }

    pub fn runFunction(self: *Interpreter, fn_id: types.FnId, args: []const Value) InterpError!Value {
        const f = self.mod.getFn(fn_id);
        if (!f.has_body or f.blocks.len == 0) return .unit;

        const fid = self.next_frame_id;
        self.next_frame_id += 1;

        const slots = try self.gpa.alloc(Value, f.locals.len);
        @memset(slots, .uninit);
        for (args, 0..) |a, i| {
            if (i < slots.len) slots[i] = a;
        }
        const frame_idx = self.frames.items.len;
        try self.frames.append(self.gpa, .{ .id = fid, .fn_id = fn_id, .slots = slots, .alive = true });
        defer {
            // Mark frame dead so any dangling reference targeting it triggers DynamicUseAfterFree!
            self.frames.items[frame_idx].alive = false;
            self.expireBorrowsForFrame(fid);
        }

        var cur_bb: usize = 0;
        while (true) {
            if (self.fuel == 0) return error.FuelExhausted;
            self.fuel -= 1;

            const blk = f.blocks[cur_bb];
            self.expireDeadViews(fn_id, fid, slots, blk.terminator.point);
            for (blk.stmts) |stmt| {
                try self.execStmt(frame_idx, f, stmt);
                self.expireDeadViews(fn_id, fid, slots, stmt.point);
            }

            switch (blk.terminator.kind) {
                .goto => |next_bb| cur_bb = next_bb.index(),
                .branch => |br| {
                    const cv = try self.evalOperand(frame_idx, f, br.cond);
                    const cond_b = switch (cv) {
                        .bool_val => |b| b,
                        .int => |n| n != 0,
                        else => false,
                    };
                    cur_bb = if (cond_b) br.then_bb.index() else br.else_bb.index();
                },
                .switch_int => |sw| {
                    const dv = try self.evalOperand(frame_idx, f, sw.discr);
                    const d_int: u64 = switch (dv) {
                        .int => |n| n,
                        .aggregate => |ag| ag.variant,
                        .bool_val => |v| @intFromBool(v),
                        else => 0,
                    };
                    var next = sw.otherwise.index();
                    for (sw.values, 0..) |v, i| {
                        if (v == d_int and i < sw.targets.len) {
                            next = sw.targets[i].index();
                            break;
                        }
                    }
                    cur_bb = next;
                },
                .return_val => |rv| {
                    const val: Value = if (rv) |op| try self.evalOperand(frame_idx, f, op) else .unit;
                    // Validate returned reference does not point to this dying stack frame!
                    if (val == .ref_val and (val.ref_val.target.frame_id == fid or self.borrows.items[val.ref_val.borrow_id].expired_target)) {
                        return error.DynamicUseAfterFree;
                    }
                    return val;
                },
                .tail_call => |tc| {
                    if (tc.callee == .direct) {
                        var targs = try self.gpa.alloc(Value, tc.args.len);
                        defer self.gpa.free(targs);
                        for (tc.args, 0..) |a, i| targs[i] = try self.evalOperand(frame_idx, f, a);
                        return try self.runFunction(tc.callee.direct, targs);
                    }
                    return .unit;
                },
                .abort => return error.DynamicTrapAbort,
            }
        }
    }

    fn expireDeadViews(self: *Interpreter, fn_id: types.FnId, fid: u32, slots: []const Value, point: nir.StmtPoint) void {
        if (self.live_after.len != 0) {
            const live = self.live_after[fn_id.index()].row(point);
            for (self.borrows.items, 0..) |*tag, id| {
                if (tag.owner_frame != fid or !tag.active) continue;
                var it = live.iterator();
                while (it.next()) |lid| {
                    if (slots[lid].holdsBorrow(id)) break;
                } else tag.active = false;
            }
        }
    }

    fn execStmt(self: *Interpreter, frame_idx: usize, f: *const nir.NirFn, stmt: nir.Stmt) InterpError!void {
        const fid = self.frames.items[frame_idx].id;
        switch (stmt.kind) {
            .assign => |a| {
                const val = try self.evalRvalue(frame_idx, f, a.dest, a.rvalue);
                try self.writePlace(frame_idx, a.dest, val);
            },
            .activate_two_phase => |lid| {
                for (self.borrows.items) |*b| {
                    if (!b.expired_target and b.owner_frame == fid and b.owner_local == lid.index() and b.reserved) {
                        try self.checkDynamicWrite(b.target, b.parent);
                        b.reserved = false;
                        b.active = true;
                    }
                }
            },
            .call => |c| {
                var arg_vals = try self.gpa.alloc(Value, c.args.len);
                defer self.gpa.free(arg_vals);
                for (c.args, 0..) |op, i| arg_vals[i] = try self.evalOperand(frame_idx, f, op);

                const res: Value = switch (c.callee) {
                    .direct => |callee_id| try self.runFunction(callee_id, arg_vals),
                    .intrinsic => |ik| switch (ik) {
                        .panic_abort => return error.DynamicTrapAbort,
                        else => .unit,
                    },
                    else => .unit,
                };
                if (res == .ref_val and c.dest.root == .local) {
                    const tag = &self.borrows.items[res.ref_val.borrow_id];
                    if (!tag.active) {
                        tag.owner_frame = fid;
                        tag.owner_local = @backingInt(c.dest.root.local);
                        tag.active = true;
                    }
                }
                try self.writePlace(frame_idx, c.dest, res);
            },
            .drop => |dr| {
                const addr = MemAddr{ .frame_id = fid, .slot = @backingInt(dr.local) };
                try self.checkDynamicWrite(addr, null);
                self.frames.items[frame_idx].slots[dr.local.index()] = .uninit;
                self.expireBorrowsForOwner(fid, dr.local.index());
            },
            .scope_end => |lid| {
                const l = f.getLocal(lid);
                const slot_val = self.frames.items[frame_idx].slots[lid.index()];
                if (l.is_param and l.pass_mode == .out_view) {
                    if (slot_val != .ref_val or (try self.loadAddr(slot_val.ref_val.target)) == .uninit) return error.DynamicUninitializedRead;
                    self.borrows.items[slot_val.ref_val.borrow_id].active = false;
                } else if (l.usage == .linear and slot_val != .uninit) {
                    return error.DynamicLinearLeak;
                }
                const addr = MemAddr{ .frame_id = fid, .slot = @backingInt(lid) };
                // A dead temporary can still hold a reference. Poison its tag before the slot can be reused.
                for (self.borrows.items) |*borrow| if (borrow.target.overlaps(addr)) {
                    borrow.expired_target = true;
                    borrow.active = false;
                };
                self.frames.items[frame_idx].slots[lid.index()] = .uninit;
                self.expireBorrowsForOwner(fid, lid.index());
            },
            .box_unbox => |bu| {
                const bv = try self.readPlace(frame_idx, nir.Place.local(bu.src));
                self.frames.items[frame_idx].slots[bu.src.index()] = .uninit;
                const inner = if (bv == .box_ptr and bv.box_ptr < self.heap.items.len) self.heap.items[bv.box_ptr] else bv;
                try self.writePlace(frame_idx, nir.Place.local(bu.dest), inner);
            },
            .nop => {},
        }
    }

    fn integerBinary(self: *const Interpreter, op: nir.BinOp, ty: types.MonoTypeId, lhs: u64, rhs: u64) InterpError!Value {
        const it: types.IntType = if (self.mod.type_arena) |arena| switch (arena.getMono(ty)) {
            .int_ty => |it| it,
            else => return error.UnsupportedOperation,
        } else .{ .bits = 64, .signed = false };
        if (it.bits > 64) return error.UnsupportedOperation;
        const modulus = @as(i256, 1) << @intCast(it.bits);
        const min = if (it.signed) -@divTrunc(modulus, 2) else 0;
        const max = if (it.signed) @divTrunc(modulus, 2) - 1 else modulus - 1;
        const x = @as(i256, lhs) & (modulus - 1);
        const y = @as(i256, rhs) & (modulus - 1);
        const a = if (x > max) x - modulus else x;
        const b = if (y > max) y - modulus else y;
        const n = switch (op) {
            .eq => return .{ .bool_val = a == b },
            .ne => return .{ .bool_val = a != b },
            .lt => return .{ .bool_val = a < b },
            .le => return .{ .bool_val = a <= b },
            .gt => return .{ .bool_val = a > b },
            .ge => return .{ .bool_val = a >= b },
            .add, .add_wrap, .add_sat => a + b,
            .sub, .sub_wrap, .sub_sat => a - b,
            .mul, .mul_wrap => a * b,
            .div, .rem => blk: {
                if (b == 0 or (it.signed and a == min and b == -1)) return error.DynamicTrapAbort;
                break :blk if (op == .div) @divTrunc(a, b) else @rem(a, b);
            },
            .bit_and => a & b,
            .bit_or => a | b,
            .bit_xor => a ^ b,
            .shl, .shr => if (b < 0 or b >= it.bits) return error.DynamicTrapAbort else if (op == .shl) a << @intCast(b) else a >> @intCast(b),
        };
        const result = switch (op) {
            .add, .sub, .mul => if (n < min or n > max) return error.DynamicTrapAbort else n,
            .add_sat, .sub_sat => std.math.clamp(n, min, max),
            else => n,
        };
        return .{ .int = @intCast(result & (modulus - 1)) };
    }

    fn evalRvalue(self: *Interpreter, frame_idx: usize, f: *const nir.NirFn, dest: nir.Place, rv: nir.Rvalue) InterpError!Value {
        const fid = self.frames.items[frame_idx].id;
        return switch (rv) {
            .use => |op| try self.evalOperand(frame_idx, f, op),
            .binary => |b| blk: {
                const lv = try self.evalOperand(frame_idx, f, b.lhs);
                const rval = try self.evalOperand(frame_idx, f, b.rhs);
                if (lv == .bool_val and rval == .bool_val) {
                    const left = @intFromBool(lv.bool_val);
                    const right = @intFromBool(rval.bool_val);
                    break :blk .{ .bool_val = switch (b.op) {
                        .eq => left == right,
                        .ne => left != right,
                        .lt => left < right,
                        .le => left <= right,
                        .gt => left > right,
                        .ge => left >= right,
                        else => return error.UnsupportedOperation,
                    } };
                }
                if (lv != .int or rval != .int) return error.UnsupportedOperation;
                break :blk try self.integerBinary(b.op, b.operand_ty, lv.int, rval.int);
            },
            .unary => |u| blk: {
                const v = try self.evalOperand(frame_idx, f, u.operand);
                break :blk switch (u.op) {
                    .not => if (v == .bool_val) .{ .bool_val = !v.bool_val } else error.UnsupportedOperation,
                    .neg => if (v == .int) self.integerBinary(.sub, u.operand_ty, 0, v.int) else error.UnsupportedOperation,
                };
            },
            inline .borrow, .reborrow => |br, tag| blk: {
                var parent: ?u32 = null;
                const addr = try self.addrOfPlace(frame_idx, br.place, &parent);
                const reserved = tag == .borrow and br.two_phase;
                if (parent) |id| {
                    if (br.kind != .shared and self.borrows.items[id].kind == .shared) return error.DynamicAliasViolation;
                }
                if (!reserved) {
                    if (br.kind == .shared) try self.checkDynamicRead(addr, parent) else try self.checkDynamicWrite(addr, parent);
                }
                const bid: u32 = @intCast(self.borrows.items.len);
                try self.borrows.append(self.gpa, .{
                    .target = addr,
                    .kind = br.kind,
                    .parent = parent,
                    .reserved = reserved,
                    .active = !reserved,
                    .owner_frame = fid,
                    .owner_local = if (dest.root == .local) @backingInt(dest.root.local) else 0,
                });
                break :blk .{ .ref_val = .{ .target = addr, .kind = br.kind, .borrow_id = bid } };
            },
            .aggregate => |ag| blk: {
                const fvals = try self.val_arena.allocator().alloc(Value, ag.fields.len);
                for (ag.fields, 0..) |op, i| fvals[i] = try self.evalOperand(frame_idx, f, op);
                break :blk .{ .aggregate = .{ .variant = ag.variant_index, .fields = fvals } };
            },
            .box_new => |bn| blk: {
                const inner = try self.evalOperand(frame_idx, f, bn.inner);
                const idx: u32 = @intCast(self.heap.items.len);
                try self.heap.append(self.gpa, inner);
                break :blk .{ .box_ptr = idx };
            },
            .mmio_read, .len_of => |p| try self.readPlace(frame_idx, p),
        };
    }

    fn evalOperand(self: *Interpreter, frame_idx: usize, f: *const nir.NirFn, op: nir.Operand) InterpError!Value {
        return switch (op) {
            .constant => |c| constToValue(c),
            .copy => |p| try self.readPlace(frame_idx, p),
            .move => |p| blk: {
                const val = try self.readPlace(frame_idx, p);
                if (p.root == .local and p.projs.len == 0) {
                    const l = f.getLocal(p.root.local);
                    if (l.usage != .copy) {
                        const addr = MemAddr{ .frame_id = self.frames.items[frame_idx].id, .slot = @backingInt(p.root.local) };
                        try self.checkDynamicWrite(addr, null);
                        self.frames.items[frame_idx].slots[p.root.local.index()] = .uninit;
                    }
                }
                break :blk val;
            },
        };
    }

    fn addrOfPlace(self: *Interpreter, frame_idx: usize, p: nir.Place, through: ?*?u32) InterpError!MemAddr {
        var addr: MemAddr = switch (p.root) {
            .local => |lid| .{ .frame_id = self.frames.items[frame_idx].id, .slot = @backingInt(lid) },
            .static_var => |sid| .{ .frame_id = 0, .slot = @backingInt(sid) },
        };
        for (p.projs) |proj| {
            if (proj == .field) {
                addr.fields = try std.mem.concat(self.val_arena.allocator(), u16, &.{ addr.fields, &.{proj.field} });
            } else if (proj == .deref) {
                const v = try self.loadAddr(addr);
                if (v == .ref_val) {
                    if (self.borrows.items[v.ref_val.borrow_id].expired_target) return error.DynamicUseAfterFree;
                    if (through) |out| out.* = v.ref_val.borrow_id;
                    addr = v.ref_val.target;
                }
            }
        }
        return addr;
    }

    fn resolveAddr(self: *Interpreter, addr: MemAddr) InterpError!*Value {
        var value = if (addr.frame_id == 0) &self.statics[addr.slot] else blk: {
            for (self.frames.items) |fr| {
                if (fr.id != addr.frame_id) continue;
                if (!fr.alive) return error.DynamicUseAfterFree;
                break :blk &fr.slots[addr.slot];
            }
            return error.DynamicUseAfterFree;
        };
        for (addr.fields) |i| {
            if (value.* == .uninit) return error.DynamicUninitializedRead;
            if (value.* != .aggregate or i >= value.aggregate.fields.len) return error.UnsupportedOperation;
            value = &value.aggregate.fields[i];
        }
        return value;
    }

    fn loadAddr(self: *Interpreter, addr: MemAddr) InterpError!Value {
        return (try self.resolveAddr(addr)).*;
    }

    fn readPlace(self: *Interpreter, frame_idx: usize, p: nir.Place) InterpError!Value {
        var through: ?u32 = null;
        const addr = try self.addrOfPlace(frame_idx, p, &through);
        try self.checkDynamicRead(addr, through);
        const val = try self.loadAddr(addr);
        if (val == .uninit) return error.DynamicUninitializedRead;
        if (val == .ref_val and self.borrows.items[val.ref_val.borrow_id].expired_target) return error.DynamicUseAfterFree;
        return val;
    }

    fn writePlace(self: *Interpreter, frame_idx: usize, p: nir.Place, val: Value) InterpError!void {
        var through: ?u32 = null;
        const addr = try self.addrOfPlace(frame_idx, p, &through);
        if (through) |id| if (self.borrows.items[id].kind == .shared) return error.DynamicAliasViolation;
        try self.checkDynamicWrite(addr, through);
        (try self.resolveAddr(addr)).* = val;
    }

    fn checkDynamicRead(self: *const Interpreter, addr: MemAddr, through: ?u32) InterpError!void {
        for (self.borrows.items, 0..) |b, i| {
            if (self.authorizedBy(through, i)) continue;
            if (b.active and b.kind != .shared and b.target.overlaps(addr)) {
                return error.DynamicAliasViolation;
            }
        }
    }

    fn checkDynamicWrite(self: *const Interpreter, addr: MemAddr, through: ?u32) InterpError!void {
        for (self.borrows.items, 0..) |b, i| {
            if (self.authorizedBy(through, i)) continue;
            if (b.active and b.target.overlaps(addr)) {
                return error.DynamicAliasViolation;
            }
        }
    }

    fn authorizedBy(self: *const Interpreter, through: ?u32, ancestor: usize) bool {
        var tag = through;
        while (tag) |id| : (tag = self.borrows.items[id].parent) {
            if (id == ancestor) return true;
        }
        return false;
    }

    fn expireBorrowsForOwner(self: *Interpreter, frame_id: u32, owner_local: usize) void {
        for (self.borrows.items) |*b| {
            if (b.owner_frame == frame_id and b.owner_local == owner_local) {
                b.active = false;
            }
        }
    }

    fn expireBorrowsForFrame(self: *Interpreter, frame_id: u32) void {
        for (self.borrows.items) |*b| {
            if (b.owner_frame == frame_id) b.active = false;
        }
    }
};

fn constToValue(c: nir.ConstVal) Value {
    return switch (c) {
        .unit => .unit,
        .int => |n| .{ .int = n },
        .bool_val => |b| .{ .bool_val = b },
        .char_val => |ch| .{ .int = ch },
        .str_val => .{ .int = 0 },
    };
}

test "NIR interpreter executes valid arithmetic and catches dynamic aliasing / linear leaks" {
    const gpa = std.testing.allocator;
    var mod = nir.NirModule.init(gpa);
    defer mod.deinit(gpa);

    // fn 0: add_wrap(a: u64, b: u64) -> u64 { a +% b }
    {
        var locals = try gpa.alloc(nir.NirLocal, 3);
        locals[0] = .{ .id = @fromBackingInt(@intCast(0)), .name = .empty, .ty = .u64_ty, .usage = .copy, .is_view = false, .is_param = true };
        locals[1] = .{ .id = @fromBackingInt(@intCast(1)), .name = .empty, .ty = .u64_ty, .usage = .copy, .is_view = false, .is_param = true };
        locals[2] = .{ .id = @fromBackingInt(@intCast(2)), .name = .empty, .ty = .u64_ty, .usage = .copy, .is_view = false };
        var stmts = try gpa.alloc(nir.Stmt, 1);
        stmts[0] = .{
            .point = 0,
            .kind = .{ .assign = .{
                .dest = nir.Place.local(@fromBackingInt(@intCast(2))),
                .rvalue = .{ .binary = .{
                    .op = .add_wrap,
                    .lhs = .{ .copy = nir.Place.local(@fromBackingInt(@intCast(0))) },
                    .rhs = .{ .copy = nir.Place.local(@fromBackingInt(@intCast(1))) },
                } },
            } },
        };
        var blocks = try gpa.alloc(nir.BasicBlock, 1);
        blocks[0] = .{
            .id = .entry,
            .stmts = stmts,
            .terminator = .{ .point = 1, .kind = .{ .return_val = .{ .copy = nir.Place.local(@fromBackingInt(@intCast(2))) } } },
        };
        try mod.fns.append(gpa, .{
            .id = @fromBackingInt(@intCast(0)),
            .name = .empty,
            .span = base.Span.dummy,
            .has_body = true,
            .param_count = 2,
            .locals = locals,
            .blocks = blocks,
            .succ_csr = try base.Csr(u32).empty(gpa, 1),
            .pred_csr = try base.Csr(u32).empty(gpa, 1),
        });
    }

    // fn 1: dynamic alias violation: x = 1; r = &x; x = 2; return *r;
    {
        var locals = try gpa.alloc(nir.NirLocal, 2);
        locals[0] = .{ .id = @fromBackingInt(@intCast(0)), .name = .empty, .ty = .u64_ty, .usage = .copy, .is_view = false };
        locals[1] = .{ .id = @fromBackingInt(@intCast(1)), .name = .empty, .ty = .u64_ty, .usage = .copy, .is_view = true };
        var stmts = try gpa.alloc(nir.Stmt, 3);
        stmts[0] = .{ .point = 0, .kind = .{ .assign = .{ .dest = nir.Place.local(@fromBackingInt(@intCast(0))), .rvalue = .{ .use = .{ .constant = .{ .int = 1 } } } } } };
        stmts[1] = .{ .point = 1, .kind = .{ .assign = .{ .dest = nir.Place.local(@fromBackingInt(@intCast(1))), .rvalue = .{ .borrow = .{ .kind = .shared, .place = nir.Place.local(@fromBackingInt(@intCast(0))) } } } } };
        stmts[2] = .{ .point = 2, .kind = .{ .assign = .{ .dest = nir.Place.local(@fromBackingInt(@intCast(0))), .rvalue = .{ .use = .{ .constant = .{ .int = 2 } } } } } };
        var blocks = try gpa.alloc(nir.BasicBlock, 1);
        blocks[0] = .{ .id = .entry, .stmts = stmts, .terminator = .{ .point = 3, .kind = .{ .return_val = null } } };
        try mod.fns.append(gpa, .{
            .id = @fromBackingInt(@intCast(1)),
            .name = .empty,
            .span = base.Span.dummy,
            .has_body = true,
            .locals = locals,
            .blocks = blocks,
            .succ_csr = try base.Csr(u32).empty(gpa, 1),
            .pred_csr = try base.Csr(u32).empty(gpa, 1),
        });
    }

    var interp = try Interpreter.init(gpa, &mod, 1000);
    defer interp.deinit();

    const res = try interp.runFunction(@fromBackingInt(@intCast(0)), &.{ .{ .int = 19 }, .{ .int = 23 } });
    try std.testing.expectEqual(@as(u64, 42), res.int);

    try std.testing.expectError(error.DynamicAliasViolation, interp.runFunction(@fromBackingInt(@intCast(1)), &.{}));
}
