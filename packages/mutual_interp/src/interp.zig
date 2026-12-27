const std = @import("std");
const base = @import("mutual_base");
const types = @import("mutual_types");
const nir = @import("mutual_nir");

pub const InterpError = error{ DynamicAliasViolation, DynamicUseAfterFree, DynamicUninitializedRead, DynamicLinearLeak, DynamicTrapAbort, FuelExhausted, UnsupportedOperation, OutOfMemory };

pub const MemAddr = struct {
    frame_id: u32,
    slot: u32,
    fields: []const u32 = &.{},
    /// Pseudo frame for `Box` cells: `slot` indexes the heap.
    pub const heap_frame: u32 = std.math.maxInt(u32);
    pub fn overlaps(a: MemAddr, b: MemAddr) bool {
        const n = @min(a.fields.len, b.fields.len);
        return a.frame_id == b.frame_id and a.slot == b.slot and std.mem.eql(u32, a.fields[0..n], b.fields[0..n]);
    }
};

/// A borrow stays usable until a conflicting access invalidates it; using it afterwards traps.
/// Nothing here depends on the static liveness analysis.
pub const BorrowTag = struct { target: MemAddr, kind: nir.BorrowKind, expired_target: bool = false, parent: ?u32 = null, reserved: bool = false, invalidated: bool = false, owner_frame: u32, owner_local: u32 };

pub const Value = union(enum) {
    uninit,
    unit,
    int: u64,
    bool_val: bool,
    ref_val: struct { target: MemAddr, kind: nir.BorrowKind, borrow_id: u32 },
    box_ptr: u32,
    /// A function value: the instance it calls.
    fn_ref: u32,
    /// `code`: for a closure, the instance of its body (`no_code` otherwise).
    aggregate: struct { variant: u16, fields: []Value, code: u32 = no_code },

    pub const no_code = std.math.maxInt(u32);

    /// Does a partially moved value still hold anything?
    fn anyLive(self: Value) bool {
        if (self == .uninit) return false;
        if (self != .aggregate or self.aggregate.fields.len == 0) return true;
        for (self.aggregate.fields) |fld| if (fld.anyLive()) return true;
        return false;
    }
    fn hasHole(self: Value) bool {
        if (self == .uninit) return true;
        if (self == .aggregate) for (self.aggregate.fields) |fld| if (fld.hasHole()) return true;
        return false;
    }
};

const Frame = struct { id: u32, fn_id: types.FnId, slots: []Value, alive: bool = true };

pub const Interpreter = struct {
    gpa: std.mem.Allocator,
    mod: *const nir.NirModule,
    fuel: u64,
    statics: []Value = &.{},
    frames: std.ArrayList(Frame) = .empty,
    heap: std.ArrayList(Value) = .empty,
    /// One heap cell per string literal, keyed by its bytes' address in the module.
    strings: std.AutoHashMapUnmanaged(usize, Value) = .empty,
    /// `freed[i]`: heap cell `i` was released (its Box was dropped, overwritten or unboxed).
    freed: std.ArrayList(bool) = .empty,
    borrows: std.ArrayList(BorrowTag) = .empty,
    /// Ids of borrows that are neither invalidated nor expired; only these can still change state.
    live: std.ArrayList(u32) = .empty,
    next_frame_id: u32 = 1,
    val_arena: std.heap.ArenaAllocator,

    pub fn init(gpa: std.mem.Allocator, mod: *const nir.NirModule, fuel: u64) !Interpreter {
        var self = Interpreter{ .gpa = gpa, .mod = mod, .fuel = fuel, .val_arena = std.heap.ArenaAllocator.init(gpa) };
        errdefer self.deinit();
        self.statics = try gpa.alloc(Value, mod.statics.items.len);
        for (mod.statics.items, 0..) |st, i| self.statics[i] = constToValue(st.init_val);
        return self;
    }

    pub fn deinit(self: *Interpreter) void {
        for (self.frames.items) |fr| self.gpa.free(fr.slots);
        self.frames.deinit(self.gpa);
        if (self.statics.len > 0) self.gpa.free(self.statics);
        self.heap.deinit(self.gpa);
        self.strings.deinit(self.gpa);
        self.freed.deinit(self.gpa);
        self.borrows.deinit(self.gpa);
        self.live.deinit(self.gpa);
        self.val_arena.deinit();
    }

    fn evalArgs(self: *Interpreter, fi: usize, f: *const nir.NirFn, ops: []const nir.Operand) InterpError![]Value {
        const vals = try self.gpa.alloc(Value, ops.len);
        errdefer self.gpa.free(vals);
        for (ops, 0..) |op, i| vals[i] = try self.evalOp(fi, f, op);
        return vals;
    }

    pub fn runFunction(self: *Interpreter, fn_id: types.FnId, args: []const Value) InterpError!Value {
        // `become` replaces the running frame: the loop starts the target in a fresh frame, so a chain
        // of tail calls runs in constant interpreter stack, as it does natively.
        var cur_fn = fn_id;
        var cur_args = args;
        var owned_args: ?[]Value = null;
        defer if (owned_args) |oa| self.gpa.free(oa);
        frames: while (true) {
            const f = self.mod.getFn(cur_fn);
            // An `extern` body is not the interpreter's to run.
            if (!f.has_body or f.blocks.len == 0) return error.UnsupportedOperation;
            const fid = self.next_frame_id;
            self.next_frame_id += 1;
            try self.frames.ensureUnusedCapacity(self.gpa, 1);
            const slots = try self.gpa.alloc(Value, f.locals.len);
            @memset(slots, .uninit);
            for (cur_args, 0..) |a, i| if (i < slots.len) {
                slots[i] = a;
            };
            const fi = self.frames.items.len;
            self.frames.appendAssumeCapacity(.{ .id = fid, .fn_id = cur_fn, .slots = slots });
            defer self.frames.items[fi].alive = false;

            var cur_bb: usize = 0;
            while (true) {
                if (self.fuel == 0) return error.FuelExhausted;
                self.fuel -= 1;
                const blk = f.blocks[cur_bb];
                for (blk.stmts) |stmt| try self.execStmt(fi, f, stmt);
                switch (blk.terminator.kind) {
                    .goto => |bb| cur_bb = bb.index(),
                    .branch => |br| cur_bb = if (switch (try self.evalOp(fi, f, br.cond)) {
                        .bool_val => |bv| bv,
                        .int => |n| n != 0,
                        else => false,
                    }) br.then_bb.index() else br.else_bb.index(),
                    .switch_int => |sw| {
                        const d_int: u64 = switch (try self.evalOp(fi, f, sw.discr)) {
                            .int => |n| n,
                            .aggregate => |ag| ag.variant,
                            .bool_val => |v| @intFromBool(v),
                            else => 0,
                        };
                        cur_bb = sw.otherwise.index();
                        for (sw.values, 0..) |v, i| if (v == d_int and i < sw.targets.len) {
                            cur_bb = sw.targets[i].index();
                            break;
                        };
                    },
                    .return_val => |rv| {
                        const val: Value = if (rv) |op| try self.evalOp(fi, f, op) else .unit;
                        if (val == .ref_val and (val.ref_val.target.frame_id == fid or self.borrows.items[val.ref_val.borrow_id].expired_target)) return error.DynamicUseAfterFree;
                        return val;
                    },
                    .tail_call => |tc| {
                        const targs = try self.evalArgs(fi, f, tc.args);
                        const target: types.FnId = switch (tc.callee) {
                            .direct => |cid| cid,
                            .value => |v| switch (try self.readPlace(fi, v.place)) {
                                .fn_ref => |id| @fromBackingInt(id),
                                else => {
                                    defer self.gpa.free(targs);
                                    return self.callValue(fi, f, v.place, v.kind, targs);
                                },
                            },
                            .intrinsic => {
                                self.gpa.free(targs);
                                return error.UnsupportedOperation;
                            },
                        };
                        if (owned_args) |oa| self.gpa.free(oa);
                        owned_args = targs;
                        cur_args = targs;
                        cur_fn = target;
                        continue :frames;
                    },
                    .abort => return error.DynamicTrapAbort,
                }
            }
        }
    }

    /// A call through the function value at `place`. A closure gets its environment as its body
    /// expects it (a view of the value, or the value itself); a `once` call consumes the value.
    fn callValue(self: *Interpreter, fi: usize, f: *const nir.NirFn, place: nir.Place, kind: types.FnTraitKind, args: []const Value) InterpError!Value {
        const cv = try self.readPlace(fi, place);
        switch (cv) {
            .fn_ref => |id| return self.runFunction(@fromBackingInt(id), args),
            .aggregate => |ag| {
                if (ag.code == Value.no_code) return error.UnsupportedOperation;
                const body = self.mod.getFn(@fromBackingInt(ag.code));
                const full = try self.gpa.alloc(Value, args.len + @intFromBool(body.env != .none));
                defer self.gpa.free(full);
                @memcpy(full[full.len - args.len ..], args);
                switch (body.env) {
                    .none => {},
                    .shared, .exclusive => full[0] = try self.evalRvalue(fi, f, place, .{ .borrow = .{ .kind = if (body.env == .shared) .shared else .exclusive, .place = place } }),
                    .owned => full[0] = try self.evalOp(fi, f, .{ .move = place }),
                }
                const res = try self.runFunction(@fromBackingInt(ag.code), full);
                // A `once` call of a closure that does not consume its environment itself still uses it up.
                if (kind == .fn_once and body.env != .owned) {
                    var through: ?u32 = null;
                    const addr = try self.addrOfPlace(fi, place, &through);
                    try self.checkDynamic(addr, through, true);
                    const slot = try self.resolveAddr(addr);
                    self.release(slot.*);
                    slot.* = .uninit;
                }
                return res;
            },
            else => return error.UnsupportedOperation,
        }
    }

    fn execStmt(self: *Interpreter, fi: usize, f: *const nir.NirFn, stmt: nir.Stmt) InterpError!void {
        const fid = self.frames.items[fi].id;
        switch (stmt.kind) {
            .assign => |a| try self.writePlace(fi, a.dest, try self.evalRvalue(fi, f, a.dest, a.rvalue)),
            .activate_two_phase => |lid| for (self.live.items) |id| {
                const b = &self.borrows.items[id];
                if (b.expired_target or b.owner_frame != fid or b.owner_local != lid.index() or !b.reserved) continue;
                const was = b.invalidated;
                b.reserved = false;
                try self.checkDynamic(b.target, b.parent, true);
                b.invalidated = was;
            },
            .call => |c| {
                const avals = try self.evalArgs(fi, f, c.args);
                defer self.gpa.free(avals);
                const res: Value = switch (c.callee) {
                    .direct => |cid| try self.runFunction(cid, avals),
                    .intrinsic => |ik| switch (ik) {
                        .panic_abort => return error.DynamicTrapAbort,
                        .int_widen, .int_narrow, .int_wrap => try self.convertInt(f, ik, c.args[0], c.dest, avals[0]),
                    },
                    .value => |v| try self.callValue(fi, f, v.place, v.kind, avals),
                };
                try self.writePlace(fi, c.dest, res);
            },
            .drop => |dr| {
                try self.checkDynamic(.{ .frame_id = fid, .slot = @backingInt(dr.local) }, null, true);
                self.release(self.frames.items[fi].slots[dr.local.index()]);
                self.frames.items[fi].slots[dr.local.index()] = .uninit;
            },
            .scope_end => |lid| {
                const l = f.getLocal(lid);
                const sv = self.frames.items[fi].slots[lid.index()];
                if (l.is_param and l.pass_mode == .out_view) {
                    if (sv != .ref_val or (try self.resolveAddr(sv.ref_val.target)).hasHole()) return error.DynamicUninitializedRead;
                } else if (l.usage == .linear and self.owesLinear(sv, l.ty)) return error.DynamicLinearLeak;
                const addr = MemAddr{ .frame_id = fid, .slot = @backingInt(lid) };
                for (self.live.items) |id| if (self.borrows.items[id].target.overlaps(addr)) {
                    self.borrows.items[id].expired_target = true;
                };
                if (!(l.is_param and l.pass_mode != .owned)) self.release(sv);
                self.frames.items[fi].slots[lid.index()] = .uninit;
            },
            .box_unbox => |bu| {
                const bv = try self.readPlace(fi, nir.Place.local(bu.src));
                self.frames.items[fi].slots[bu.src.index()] = .uninit;
                const inner = if (bv == .box_ptr and bv.box_ptr < self.heap.items.len) self.heap.items[bv.box_ptr] else bv;
                if (bv == .box_ptr) self.freeCell(bv.box_ptr);
                try self.writePlace(fi, nir.Place.local(bu.dest), inner);
            },
            .nop => {},
        }
    }

    /// A linear value is still owed while a linear part of it is live. Inside a declared-`linear`
    /// type any live content counts; a tuple owes only through its linear elements.
    fn owesLinear(self: *const Interpreter, v: Value, ty: types.MonoTypeId) bool {
        if (v == .uninit) return false;
        const arena = self.mod.type_arena orelse return true;
        if (!arena.isLinear(ty)) return false;
        if (arena.getMono(ty) == .tuple and v == .aggregate) {
            for (arena.getMono(ty).tuple, 0..) |ety, i| if (i < v.aggregate.fields.len and self.owesLinear(v.aggregate.fields[i], ety)) return true;
            return false;
        }
        return v.anyLive();
    }

    /// A string literal: a shared view of a heap cell holding its bytes, never freed or written.
    fn stringValue(self: *Interpreter, s: []const u8) InterpError!Value {
        const gop = try self.strings.getOrPut(self.gpa, @intFromPtr(s.ptr));
        if (gop.found_existing) return gop.value_ptr.*;
        errdefer _ = self.strings.remove(@intFromPtr(s.ptr));
        const bytes = try self.val_arena.allocator().alloc(Value, s.len);
        for (bytes, s) |*b, ch| b.* = .{ .int = ch };
        const slot: u32 = @intCast(self.heap.items.len);
        try self.heap.append(self.gpa, .{ .aggregate = .{ .variant = 0, .fields = bytes } });
        const addr: MemAddr = .{ .frame_id = MemAddr.heap_frame, .slot = slot };
        const bid: u32 = @intCast(self.borrows.items.len);
        try self.borrows.append(self.gpa, .{ .target = addr, .kind = .shared, .owner_frame = std.math.maxInt(u32), .owner_local = 0 });
        gop.value_ptr.* = .{ .ref_val = .{ .target = addr, .kind = .shared, .borrow_id = bid } };
        return gop.value_ptr.*;
    }

    /// `widen`/`narrow`/`wrap`: reinterpret the source bits by the source type, then fit them to the target.
    fn convertInt(self: *Interpreter, f: *const nir.NirFn, ik: nir.IntrinsicKind, arg: nir.Operand, dest: nir.Place, v: Value) InterpError!Value {
        const arena = self.mod.type_arena orelse return error.UnsupportedOperation;
        const src_ty = if (arg.place()) |p| arena.getMono(self.mod.placeType(arena, f, p)) else return error.UnsupportedOperation;
        var dst_ty = arena.getMono(self.mod.placeType(arena, f, dest));
        if (ik == .int_narrow) dst_ty = if (dst_ty == .named and dst_ty.named.args.len == 1) arena.getMono(dst_ty.named.args[0]) else return error.UnsupportedOperation;
        if (src_ty != .int_ty or dst_ty != .int_ty or v != .int) return error.UnsupportedOperation;
        const n = IntRange.of(src_ty.int_ty).value(v.int);
        const d = IntRange.of(dst_ty.int_ty);
        const bits: u64 = @intCast(@mod(n, d.modulus));
        return switch (ik) {
            .int_narrow => if (n < d.min or n > d.max)
                .{ .aggregate = .{ .variant = 0, .fields = &.{} } }
            else blk: {
                const fields = try self.val_arena.allocator().alloc(Value, 1);
                fields[0] = .{ .int = bits };
                break :blk .{ .aggregate = .{ .variant = 1, .fields = fields } };
            },
            else => .{ .int = bits },
        };
    }

    fn intBin(self: *const Interpreter, op: nir.BinOp, ty: types.MonoTypeId, lhs: u64, rhs: u64) InterpError!Value {
        const it: types.IntType = if (self.mod.type_arena) |a| switch (a.getMono(ty)) {
            .int_ty => |t| t,
            // A `char` is an unsigned code at run time. (Generic code runs monomorphised, so `t` is known.)
            .char_ty => switch (op) {
                .eq, .ne, .lt, .le, .gt, .ge => .{ .bits = 64, .signed = false },
                else => return error.UnsupportedOperation,
            },
            else => return error.UnsupportedOperation,
        } else .{ .bits = 64, .signed = false };
        if (it.bits > 64) return error.UnsupportedOperation;
        const r = IntRange.of(it);
        const mod_v = r.modulus;
        const min = r.min;
        const max = r.max;
        const a = r.value(lhs);
        const b = r.value(rhs);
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
            .div, .rem => if (b == 0 or (it.signed and a == min and b == -1)) return error.DynamicTrapAbort else if (op == .div) @divTrunc(a, b) else @rem(a, b),
            .bit_and => a & b,
            .bit_or => a | b,
            .bit_xor => a ^ b,
            .shl, .shr => if (b < 0 or b >= it.bits) return error.DynamicTrapAbort else if (op == .shl) a << @intCast(b) else a >> @intCast(b),
        };
        const res = switch (op) {
            .add, .sub, .mul => if (n < min or n > max) return error.DynamicTrapAbort else n,
            .add_sat, .sub_sat => std.math.clamp(n, min, max),
            else => n,
        };
        return .{ .int = @intCast(res & (mod_v - 1)) };
    }

    fn evalRvalue(self: *Interpreter, fi: usize, f: *const nir.NirFn, dest: nir.Place, rv: nir.Rvalue) InterpError!Value {
        return switch (rv) {
            .use => |op| self.evalOp(fi, f, op),
            .binary => |b| blk: {
                const lv = try self.evalOp(fi, f, b.lhs);
                const rval = try self.evalOp(fi, f, b.rhs);
                if (lv == .unit and rval == .unit and (b.op == .eq or b.op == .ne)) break :blk .{ .bool_val = b.op == .eq };
                if (lv == .bool_val and rval == .bool_val) {
                    const l = @intFromBool(lv.bool_val);
                    const r = @intFromBool(rval.bool_val);
                    break :blk .{ .bool_val = switch (b.op) {
                        .eq => l == r,
                        .ne => l != r,
                        .lt => l < r,
                        .le => l <= r,
                        .gt => l > r,
                        .ge => l >= r,
                        else => return error.UnsupportedOperation,
                    } };
                }
                if (lv != .int or rval != .int) return error.UnsupportedOperation;
                break :blk self.intBin(b.op, b.operand_ty, lv.int, rval.int);
            },
            .unary => |u| blk: {
                const v = try self.evalOp(fi, f, u.operand);
                break :blk switch (u.op) {
                    .not => if (v == .bool_val) .{ .bool_val = !v.bool_val } else error.UnsupportedOperation,
                    .neg => if (v == .int) self.intBin(.sub, u.operand_ty, 0, v.int) else error.UnsupportedOperation,
                };
            },
            inline .borrow, .reborrow => |br, tag| blk: {
                var parent: ?u32 = null;
                const addr = try self.addrOfPlace(fi, br.place, &parent);
                const reserved = tag == .borrow and br.two_phase;
                if (parent != null and br.kind != .shared and self.borrows.items[parent.?].kind == .shared) return error.DynamicAliasViolation;
                if (!reserved) try self.checkDynamic(addr, parent, br.kind != .shared);
                // `&out π` destroys what π held; the callee has to fill it before anyone reads it.
                if (br.kind == .out) {
                    const slot = try self.resolveForWrite(addr, f, br.place);
                    self.release(slot.*);
                    uninitLeaves(slot);
                } else if ((try self.resolveAddr(addr)).hasHole()) return error.DynamicUninitializedRead;
                const bid: u32 = @intCast(self.borrows.items.len);
                self.pruneLive();
                try self.live.append(self.gpa, bid);
                try self.borrows.append(self.gpa, .{ .target = addr, .kind = br.kind, .parent = parent, .reserved = reserved, .owner_frame = self.frames.items[fi].id, .owner_local = if (dest.root == .local) @backingInt(dest.root.local) else 0 });
                break :blk .{ .ref_val = .{ .target = addr, .kind = br.kind, .borrow_id = bid } };
            },
            .aggregate => |ag| blk: {
                const fvals = try self.val_arena.allocator().alloc(Value, ag.fields.len);
                for (ag.fields, 0..) |op, i| fvals[i] = try self.evalOp(fi, f, op);
                break :blk .{ .aggregate = .{ .variant = ag.variant_index, .fields = fvals, .code = if (ag.body == .none) Value.no_code else @backingInt(ag.body) } };
            },
            .fn_ref => |r| .{ .fn_ref = @backingInt(r.fn_id) },
            .box_new => |bn| blk: {
                const idx: u32 = @intCast(self.heap.items.len);
                try self.heap.append(self.gpa, try self.evalOp(fi, f, bn.inner));
                break :blk .{ .box_ptr = idx };
            },
            .len_of => |p| blk: {
                var v = try self.readPlaceShallow(fi, p);
                while (v == .ref_val) v = (try self.resolveAddr(v.ref_val.target)).*;
                break :blk if (v == .aggregate) .{ .int = v.aggregate.fields.len } else error.UnsupportedOperation;
            },
        };
    }

    fn evalOp(self: *Interpreter, fi: usize, f: *const nir.NirFn, op: nir.Operand) InterpError!Value {
        return switch (op) {
            .constant => |c| if (c == .str_val) try self.stringValue(c.str_val) else constToValue(c),
            .copy => |p| self.dupe(try self.readPlace(fi, p)),
            // A move empties the place it reads, wherever that place resolves to.
            .move => |p| blk: {
                const val = try self.readPlace(fi, p);
                const is_copy = if (p.projs.len == 0 and p.root == .local) f.getLocal(p.root.local).usage == .copy else if (self.mod.type_arena) |arena| (if (self.mod.resolvePlace(arena, f, p)) |rp| arena.isCopy(rp.ty) else false) else false;
                if (!is_copy) {
                    var through: ?u32 = null;
                    const addr = try self.addrOfPlace(fi, p, &through);
                    if (through != null and self.borrows.items[through.?].kind == .shared) return error.DynamicAliasViolation;
                    try self.checkDynamic(addr, through, true);
                    (try self.resolveAddr(addr)).* = .uninit;
                    break :blk val;
                }
                break :blk try self.dupe(val);
            },
        };
    }

    fn addrOfPlace(self: *Interpreter, fi: usize, p: nir.Place, through: ?*?u32) InterpError!MemAddr {
        var addr: MemAddr = switch (p.root) {
            .local => |lid| .{ .frame_id = self.frames.items[fi].id, .slot = @backingInt(lid) },
            .static_var => |sid| .{ .frame_id = 0, .slot = @backingInt(sid) },
        };
        for (p.projs) |proj| {
            if (proj == .field) addr.fields = try std.mem.concat(self.val_arena.allocator(), u32, &.{ addr.fields, &.{proj.field.index} }) else if (proj == .index) {
                const iv = self.frames.items[fi].slots[@backingInt(proj.index)];
                if (iv != .int) return error.DynamicUninitializedRead;
                const arr = (try self.resolveAddr(addr)).*;
                if (arr != .aggregate) return error.DynamicUninitializedRead;
                // Out of bounds is a runtime panic, the same trap as a failed checked operation.
                const idx = if (self.mod.type_arena) |arena| blk: {
                    const ty = self.mod.getFn(self.frames.items[fi].fn_id).getLocal(proj.index).ty;
                    break :blk IntRange.of(arena.getMono(ty).int_ty).value(iv.int);
                } else iv.int;
                if (idx < 0 or idx >= arr.aggregate.fields.len) return error.DynamicTrapAbort;
                addr.fields = try std.mem.concat(self.val_arena.allocator(), u32, &.{ addr.fields, &.{@intCast(idx)} });
            } else if (proj == .deref) {
                const v = (try self.resolveAddr(addr)).*;
                if (v == .ref_val) {
                    // Only accesses that overlap this borrow's own target end it, so a field view
                    // outlives the whole-value view it was derived from.
                    if (self.borrows.items[v.ref_val.borrow_id].expired_target) return error.DynamicUseAfterFree;
                    if (self.borrows.items[v.ref_val.borrow_id].invalidated) return error.DynamicAliasViolation;
                    if (through) |out| out.* = v.ref_val.borrow_id;
                    addr = v.ref_val.target;
                } else if (v == .box_ptr) addr = .{ .frame_id = MemAddr.heap_frame, .slot = v.box_ptr } else if (v == .uninit) return error.DynamicUninitializedRead;
            }
        }
        return addr;
    }

    fn resolveAddr(self: *Interpreter, addr: MemAddr) InterpError!*Value {
        var value = if (addr.frame_id == 0) &self.statics[addr.slot] else if (addr.frame_id == MemAddr.heap_frame) (if (self.isFreed(addr.slot)) return error.DynamicUseAfterFree else &self.heap.items[addr.slot]) else blk: {
            // Frames are never removed and ids are handed out in push order, so id `n` sits at index `n - 1`.
            const fr = self.frames.items[addr.frame_id - 1];
            std.debug.assert(fr.id == addr.frame_id);
            break :blk if (fr.alive) &fr.slots[addr.slot] else return error.DynamicUseAfterFree;
        };
        for (addr.fields) |i| {
            if (value.* == .uninit) return error.DynamicUninitializedRead;
            if (value.* != .aggregate or i >= value.aggregate.fields.len) return error.UnsupportedOperation;
            value = &value.aggregate.fields[i];
        }
        return value;
    }

    // In W<t> containing V<t>, V's arguments still refer to W's parameters.
    const TypeEnv = struct { args: []const types.MonoTypeId, outer: ?*const TypeEnv };

    fn fieldCount(arena: *const types.TypeArena, ty: types.MonoTypeId, path: []const nir.Projection, env: ?*const TypeEnv) ?usize {
        const mono = arena.getMono(ty);
        if (mono == .type_param) {
            const scope = env orelse return null;
            const index = mono.type_param.index;
            if (index >= scope.args.len) return null;
            return fieldCount(arena, scope.args[index], path, scope.outer);
        }
        if (mono == .named and (path.len == 0 or path[0] == .field)) {
            const def = arena.getTypeDef(mono.named.def);
            if (def.kind != .struct_def or def.builtin != .none) return null;
            if (path.len == 0) return def.fields.len;
            const index = path[0].field.index;
            if (index >= def.fields.len) return null;
            return fieldCount(arena, def.fields[index].ty, path[1..], &.{ .args = mono.named.args, .outer = env });
        }
        if (path.len == 0) return if (mono == .tuple) mono.tuple.len else null;
        const next = nir.ir.stepProjection(arena, .{ .ty = ty }, path[0]) orelse return null;
        return fieldCount(arena, next.ty, path[1..], env);
    }

    fn resolveForWrite(self: *Interpreter, addr: MemAddr, f: *const nir.NirFn, p: nir.Place) InterpError!*Value {
        // Dereferences and indices require existing storage. Only trailing fields can create it.
        var start = p.projs.len;
        while (start > 0 and p.projs[start - 1] == .field) start -= 1;
        var base_addr = addr;
        base_addr.fields = addr.fields[0 .. addr.fields.len - (p.projs.len - start)];
        var slot = try self.resolveAddr(base_addr);
        for (p.projs[start..], start..) |proj, i| {
            if (slot.* == .uninit) {
                const arena = self.mod.type_arena orelse return error.DynamicUninitializedRead;
                const count = fieldCount(arena, self.mod.rootType(f, p), p.projs[0..i], null) orelse return error.DynamicUninitializedRead;
                const fields = try self.val_arena.allocator().alloc(Value, count);
                @memset(fields, .uninit);
                slot.* = .{ .aggregate = .{ .variant = 0, .fields = fields } };
            }
            if (slot.* != .aggregate or proj.field.index >= slot.aggregate.fields.len) return error.UnsupportedOperation;
            slot = &slot.aggregate.fields[proj.field.index];
        }
        return slot;
    }

    fn readPlaceShallow(self: *Interpreter, fi: usize, p: nir.Place) InterpError!Value {
        var through: ?u32 = null;
        const addr = try self.addrOfPlace(fi, p, &through);
        try self.checkDynamic(addr, through, false);
        const val = (try self.resolveAddr(addr)).*;
        if (val == .uninit) return error.DynamicUninitializedRead;
        if (val == .ref_val and self.borrows.items[val.ref_val.borrow_id].expired_target) return error.DynamicUseAfterFree;
        return val;
    }

    fn readPlace(self: *Interpreter, fi: usize, p: nir.Place) InterpError!Value {
        const val = try self.readPlaceShallow(fi, p);
        if (val.hasHole()) return error.DynamicUninitializedRead;
        return val;
    }

    fn writePlace(self: *Interpreter, fi: usize, p: nir.Place, val: Value) InterpError!void {
        var through: ?u32 = null;
        const addr = try self.addrOfPlace(fi, p, &through);
        if (through != null and self.borrows.items[through.?].kind == .shared) return error.DynamicAliasViolation;
        try self.checkDynamic(addr, through, true);
        const f = self.mod.getFn(self.frames.items[fi].fn_id);
        const slot = try self.resolveForWrite(addr, f, p);
        // Overwriting an owned value drops it first (`:=` on a Box releases the old cell).
        if (!f.isGuardBinder(p)) self.release(slot.*);
        slot.* = val;
    }

    /// A copy must not share field storage with its source: `mut q = p; q.a := 5` leaves `p` alone.
    fn dupe(self: *Interpreter, v: Value) InterpError!Value {
        if (v != .aggregate) return v;
        const fvals = try self.val_arena.allocator().alloc(Value, v.aggregate.fields.len);
        for (v.aggregate.fields, fvals) |fv, *d| d.* = try self.dupe(fv);
        return .{ .aggregate = .{ .variant = v.aggregate.variant, .fields = fvals, .code = v.aggregate.code } };
    }

    /// `&out` keeps an aggregate's shape so the callee can fill it field by field.
    fn uninitLeaves(v: *Value) void {
        if (v.* == .aggregate and v.aggregate.fields.len > 0) {
            for (v.aggregate.fields) |*fv| uninitLeaves(fv);
        } else v.* = .uninit;
    }

    /// Release every Box cell an owned value holds, recursively.
    fn release(self: *Interpreter, v: Value) void {
        switch (v) {
            .box_ptr => |p| if (p < self.heap.items.len and !self.isFreed(p)) {
                const inner = self.heap.items[p];
                self.freeCell(p);
                self.release(inner);
            },
            .aggregate => |ag| for (ag.fields) |fv| self.release(fv),
            else => {},
        }
    }

    fn isFreed(self: *const Interpreter, p: u32) bool {
        return p < self.freed.items.len and self.freed.items[p];
    }

    /// Mark a heap cell released; a borrow into it then traps as use-after-free.
    fn freeCell(self: *Interpreter, p: u32) void {
        if (p >= self.freed.items.len) {
            const old = self.freed.items.len;
            self.freed.resize(self.gpa, p + 1) catch return;
            @memset(self.freed.items[old..], false);
        }
        self.freed.items[p] = true;
        for (self.live.items) |id| {
            const b = &self.borrows.items[id];
            if (b.target.frame_id == MemAddr.heap_frame and b.target.slot == p) b.expired_target = true;
        }
    }

    /// Drop ids whose borrow can no longer change state. Runs only when a borrow is created,
    /// never while `live` is being iterated.
    /// A shared borrow made on every loop iteration stays live until its target's scope
    /// ends, so such loops are still quadratic; collecting tags no value refers to would fix that.
    fn pruneLive(self: *Interpreter) void {
        var w: usize = 0;
        for (self.live.items) |id| {
            const b = self.borrows.items[id];
            if (b.invalidated or b.expired_target) continue;
            self.live.items[w] = id;
            w += 1;
        }
        self.live.shrinkRetainingCapacity(w);
    }

    /// An access that conflicts with a borrow it does not go through ends that borrow.
    fn checkDynamic(self: *Interpreter, addr: MemAddr, through: ?u32, is_write: bool) InterpError!void {
        for (self.live.items) |i| {
            const b = &self.borrows.items[i];
            if (b.invalidated) continue;
            var tag = through;
            const auth = while (tag) |id| : (tag = self.borrows.items[id].parent) {
                if (id == i) break true;
            } else false;
            // A reserved two-phase borrow only observes until it is activated.
            if (!auth and (is_write or (b.kind != .shared and !b.reserved)) and b.target.overlaps(addr)) b.invalidated = true;
        }
    }
};

/// The values of an integer type, and how its stored bits read as one of them.
const IntRange = struct {
    modulus: i256,
    min: i256,
    max: i256,
    fn of(it: types.IntType) IntRange {
        const m = @as(i256, 1) << @intCast(it.bits);
        return .{ .modulus = m, .min = if (it.signed) -@divTrunc(m, 2) else 0, .max = if (it.signed) @divTrunc(m, 2) - 1 else m - 1 };
    }
    fn value(r: IntRange, raw: u64) i256 {
        const x = @as(i256, raw) & (r.modulus - 1);
        return if (x > r.max) x - r.modulus else x;
    }
};

fn constToValue(c: nir.ConstVal) Value {
    return switch (c) {
        .unit => .unit,
        .int => |n| .{ .int = n },
        .bool_val => |b| .{ .bool_val = b },
        .char_val => |ch| .{ .int = ch },
        .str_val => unreachable, // `stringValue`
    };
}

test "NIR interpreter executes valid arithmetic and catches dynamic aliasing / linear leaks" {
    const gpa = std.testing.allocator;
    var mod = nir.NirModule.init(gpa);
    defer mod.deinit(gpa);
    const l0 = nir.Place.local(@fromBackingInt(@intCast(0)));
    const l1 = nir.Place.local(@fromBackingInt(@intCast(1)));
    const l2 = nir.Place.local(@fromBackingInt(@intCast(2)));
    try mod.fns.append(gpa, .{
        .id = @fromBackingInt(@intCast(0)),
        .name = .empty,
        .span = base.Span.dummy,
        .has_body = true,
        .param_count = 2,
        .locals = try gpa.dupe(nir.NirLocal, &.{ .{ .id = @fromBackingInt(@intCast(0)), .name = .empty, .ty = .u64_ty, .usage = .copy, .is_view = false, .is_param = true }, .{ .id = @fromBackingInt(@intCast(1)), .name = .empty, .ty = .u64_ty, .usage = .copy, .is_view = false, .is_param = true }, .{ .id = @fromBackingInt(@intCast(2)), .name = .empty, .ty = .u64_ty, .usage = .copy, .is_view = false } }),
        .blocks = try gpa.dupe(nir.BasicBlock, &.{.{ .id = .entry, .stmts = try gpa.dupe(nir.Stmt, &.{.{ .point = 0, .kind = .{ .assign = .{ .dest = l2, .rvalue = .{ .binary = .{ .op = .add_wrap, .lhs = .{ .copy = l0 }, .rhs = .{ .copy = l1 } } } } } }}), .terminator = .{ .point = 1, .kind = .{ .return_val = .{ .copy = l2 } } } }}),
        .succ_csr = try base.Csr(u32).empty(gpa, 1),
        .pred_csr = try base.Csr(u32).empty(gpa, 1),
    });
    try mod.fns.append(gpa, .{
        .id = @fromBackingInt(@intCast(1)),
        .name = .empty,
        .span = base.Span.dummy,
        .has_body = true,
        .locals = try gpa.dupe(nir.NirLocal, &.{ .{ .id = @fromBackingInt(@intCast(0)), .name = .empty, .ty = .u64_ty, .usage = .copy, .is_view = false }, .{ .id = @fromBackingInt(@intCast(1)), .name = .empty, .ty = .u64_ty, .usage = .copy, .is_view = true } }),
        .blocks = try gpa.dupe(nir.BasicBlock, &.{.{ .id = .entry, .stmts = try gpa.dupe(nir.Stmt, &.{ .{ .point = 0, .kind = .{ .assign = .{ .dest = l0, .rvalue = .{ .use = .{ .constant = .{ .int = 1 } } } } } }, .{ .point = 1, .kind = .{ .assign = .{ .dest = l1, .rvalue = .{ .borrow = .{ .kind = .shared, .place = l0 } } } } }, .{ .point = 2, .kind = .{ .assign = .{ .dest = l0, .rvalue = .{ .use = .{ .constant = .{ .int = 2 } } } } } } }), .terminator = .{ .point = 3, .kind = .{ .return_val = .{ .copy = .{ .root = l1.root, .projs = &.{.deref} } } } } }}),
        .succ_csr = try base.Csr(u32).empty(gpa, 1),
        .pred_csr = try base.Csr(u32).empty(gpa, 1),
    });
    var interp = try Interpreter.init(gpa, &mod, 1000);
    defer interp.deinit();
    try std.testing.expectEqual(@as(u64, 42), (try interp.runFunction(@fromBackingInt(@intCast(0)), &.{ .{ .int = 19 }, .{ .int = 23 } })).int);
    try std.testing.expectError(error.DynamicAliasViolation, interp.runFunction(@fromBackingInt(@intCast(1)), &.{}));
}

test "field writes leave tuple siblings unreadable until initialized" {
    const gpa = std.testing.allocator;
    var arena = try types.TypeArena.init(gpa);
    defer arena.deinit(gpa);
    const pair = try arena.addMono(gpa, .{ .tuple = &.{ .u64_ty, .u64_ty } });
    var mod = nir.NirModule.init(gpa);
    defer mod.deinit(gpa);
    mod.type_arena = &arena;
    const p = nir.Place.local(nir.NirLocalId.from(0));
    const a = nir.Place{ .root = p.root, .projs = &.{.{ .field = .{ .index = 0 } }} };
    const b = nir.Place{ .root = p.root, .projs = &.{.{ .field = .{ .index = 1 } }} };
    try mod.fns.append(gpa, .{
        .id = @fromBackingInt(0),
        .name = .empty,
        .span = base.Span.dummy,
        .locals = try gpa.dupe(nir.NirLocal, &.{.{ .id = p.root.local, .name = .empty, .ty = pair, .usage = .copy, .is_view = false }}),
    });
    const f = mod.getFn(@fromBackingInt(0));
    var interp = try Interpreter.init(gpa, &mod, 100);
    defer interp.deinit();
    try interp.frames.append(gpa, .{ .id = 1, .fn_id = f.id, .slots = try gpa.dupe(Value, &.{.uninit}) });

    try interp.writePlace(0, a, .{ .int = 40 });
    try std.testing.expectEqual(40, (try interp.readPlace(0, a)).int);
    try std.testing.expectError(error.DynamicUninitializedRead, interp.readPlace(0, b));
    try std.testing.expectError(error.DynamicUninitializedRead, interp.readPlace(0, p));
    try std.testing.expectError(error.DynamicUninitializedRead, interp.evalRvalue(0, f, p, .{ .borrow = .{ .kind = .shared, .place = p } }));
    try interp.writePlace(0, b, .{ .int = 2 });
    const fields = (try interp.readPlace(0, p)).aggregate.fields;
    try std.testing.expectEqual(42, fields[0].int + fields[1].int);
}
