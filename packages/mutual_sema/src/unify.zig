const std = @import("std");
const types = @import("mutual_types");
const trace = @import("mutual_base").trace;

const MonoTypeId = types.MonoTypeId;
const TypeVarId = types.TypeVarId;
const TypeArena = types.TypeArena;

pub const UnifyError = error{ TypeMismatch, OccursCheck, OutOfMemory };
pub const SubstEntry = types.SubstEntry;

pub const Unifier = struct {
    gpa: std.mem.Allocator,
    arena: *TypeArena,
    vars: std.ArrayList(?MonoTypeId) = .empty,

    pub fn init(gpa: std.mem.Allocator, arena: *TypeArena) Unifier {
        return .{ .gpa = gpa, .arena = arena };
    }
    pub fn deinit(self: *Unifier) void {
        self.vars.deinit(self.gpa);
    }

    pub fn freshVar(self: *Unifier) !MonoTypeId {
        const vid: TypeVarId = @fromBackingInt(@intCast(@as(u32, @intCast(self.vars.items.len))));
        try self.vars.append(self.gpa, null);
        return self.arena.addMono(self.gpa, .{ .type_var = vid });
    }

    pub fn resolveMono(self: *const Unifier, id: MonoTypeId) MonoTypeId {
        var cur = id;
        for (0..64) |_| {
            if (self.arena.getMono(cur) != .type_var) return cur;
            cur = self.vars.items[self.arena.getMono(cur).type_var.index()] orelse return cur;
        }
        return cur;
    }

    pub fn occursIn(self: *const Unifier, target: TypeVarId, ty_id: MonoTypeId) bool {
        return switch (self.arena.getMono(self.resolveMono(ty_id))) {
            .type_var => |vid| vid == target,
            inline .ref_ty, .raw_ptr => |r| self.occursIn(target, r.inner),
            .slice => |s| self.occursIn(target, s),
            .array => |a| self.occursIn(target, a.elem),
            .named => |n| blk: {
                for (n.args) |a| if (self.occursIn(target, a)) break :blk true;
                break :blk false;
            },
            .tuple => |es| blk: {
                for (es) |e| if (self.occursIn(target, e)) break :blk true;
                break :blk false;
            },
            .fn_mono => |f| blk: {
                for (f.params) |p| if (self.occursIn(target, p)) break :blk true;
                break :blk self.occursIn(target, f.ret);
            },
            else => false,
        };
    }

    fn unifySlices(self: *Unifier, a: []const MonoTypeId, b: []const MonoTypeId) UnifyError!void {
        if (a.len != b.len) return error.TypeMismatch;
        for (a, b) |x, y| try self.unifyMono(x, y);
    }

    pub fn unifyMono(self: *Unifier, a_in: MonoTypeId, b_in: MonoTypeId) UnifyError!void {
        const a = self.resolveMono(a_in);
        const b = self.resolveMono(b_in);
        if (a == b) return;
        const ma = self.arena.getMono(a);
        const mb = self.arena.getMono(b);
        if (ma == .err_ty or mb == .err_ty or ma == .never or mb == .never) return;
        if (ma == .type_var) {
            if (self.occursIn(ma.type_var, b)) return error.OccursCheck;
            self.vars.items[ma.type_var.index()] = b;
            return;
        }
        if (mb == .type_var or (ma == .closure and mb == .fn_mono)) return self.unifyMono(b, a);
        if (ma == .fn_mono and mb == .closure) {
            const c = self.arena.getClosure(mb.closure);
            const ok_kind = switch (ma.fn_mono.kind) {
                .fn_once => true,
                .fn_mut => c.kind != .fn_once,
                .fn_shared => c.kind == .fn_shared,
            };
            if ((ma.fn_mono.callable == .fn_ptr and (c.captures_view or c.capture_types.len > 0)) or !ok_kind) return error.TypeMismatch;
            try self.unifySlices(ma.fn_mono.params, c.param_types);
            return self.unifyMono(ma.fn_mono.ret, c.ret_type);
        }
        if (std.meta.activeTag(ma) != std.meta.activeTag(mb)) return error.TypeMismatch;
        switch (ma) {
            .unit, .bool_ty, .char_ty, .str_ty => {},
            .int_ty => |ia| if (!ia.eql(mb.int_ty)) return error.TypeMismatch,
            .type_param => |pa| {
                if (pa.index != mb.type_param.index) return error.TypeMismatch;
                if (pa.name != mb.type_param.name) trace.log("sema.type_param_index_alias", "type params of different owners unified by index {d}", .{pa.index});
            },
            .closure => |cid| if (cid != mb.closure) return error.TypeMismatch,
            .named => |na| {
                if (na.def != mb.named.def) return error.TypeMismatch;
                try self.unifySlices(na.args, mb.named.args);
            },
            .ref_ty => |ra| {
                if (ra.kind != mb.ref_ty.kind) return error.TypeMismatch;
                try self.unifyMono(ra.inner, mb.ref_ty.inner);
            },
            .raw_ptr => |pa| {
                if (pa.is_mut != mb.raw_ptr.is_mut) return error.TypeMismatch;
                try self.unifyMono(pa.inner, mb.raw_ptr.inner);
            },
            .slice => |sa| try self.unifyMono(sa, mb.slice),
            .array => |aa| {
                if (aa.len != mb.array.len) return error.TypeMismatch;
                try self.unifyMono(aa.elem, mb.array.elem);
            },
            .tuple => |ta| try self.unifySlices(ta, mb.tuple),
            .fn_mono => |fa| {
                const fb = mb.fn_mono;
                if (fa.is_unsafe != fb.is_unsafe or fa.kind != fb.kind or fa.callable != fb.callable) return error.TypeMismatch;
                try self.unifySlices(fa.params, fb.params);
                try self.unifyMono(fa.ret, fb.ret);
            },
            else => return error.TypeMismatch,
        }
    }

    pub fn substMono(self: *Unifier, id: MonoTypeId, map: []const SubstEntry) !MonoTypeId {
        return self.arena.substitute(self.gpa, id, map, self.vars.items);
    }
    pub fn resolveDeep(self: *Unifier, id: MonoTypeId) !MonoTypeId {
        return self.substMono(id, &.{});
    }
};

test "Rank-1 unification solves type variables and rejects mismatches and occurs check" {
    const gpa = std.testing.allocator;
    var arena = try TypeArena.init(gpa);
    defer arena.deinit(gpa);
    var u = Unifier.init(gpa, &arena);
    defer u.deinit();
    const v = try u.freshVar();
    try u.unifyMono(v, .u32_ty);
    try std.testing.expectEqual(MonoTypeId.u32_ty, u.resolveMono(v));
    try std.testing.expectError(error.TypeMismatch, u.unifyMono(v, .bool_ty));
    const v2 = try u.freshVar();
    try std.testing.expectError(error.OccursCheck, u.unifyMono(v2, try arena.addMono(gpa, .{ .ref_ty = .{ .kind = .shared, .inner = v2 } })));
}
