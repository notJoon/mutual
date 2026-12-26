const std = @import("std");
const types = @import("mutual_types");

const MonoTypeId = types.MonoTypeId;
const TypeVarId = types.TypeVarId;
const TypeArena = types.TypeArena;

pub const UnifyError = error{
    TypeMismatch,
    OccursCheck,
    OutOfMemory,
};

pub const SubstEntry = types.SubstEntry;

/// Rank-1 monotype unification engine.
pub const Unifier = struct {
    gpa: std.mem.Allocator,
    arena: *TypeArena,
    /// Substitution map: TypeVarId.index() -> bound MonoTypeId (or null if unbound)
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
        return try self.arena.addMono(self.gpa, .{ .type_var = vid });
    }

    pub fn resolveMono(self: *const Unifier, id: MonoTypeId) MonoTypeId {
        var cur = id;
        var steps: usize = 0;
        while (steps < 64) : (steps += 1) {
            switch (self.arena.getMono(cur)) {
                .type_var => |vid| {
                    if (self.vars.items[vid.index()]) |bound| {
                        cur = bound;
                    } else return cur;
                },
                else => return cur,
            }
        }
        return cur;
    }

    pub fn occursIn(self: *const Unifier, target: TypeVarId, ty_id: MonoTypeId) bool {
        const cur = self.resolveMono(ty_id);
        return switch (self.arena.getMono(cur)) {
            .type_var => |vid| vid == target,
            .named => |n| {
                for (n.args) |a| if (self.occursIn(target, a)) return true;
                return false;
            },
            .ref_ty => |r| self.occursIn(target, r.inner),
            .raw_ptr => |p| self.occursIn(target, p.inner),
            .slice => |s| self.occursIn(target, s),
            .array => |a| self.occursIn(target, a.elem),
            .tuple => |elems| {
                for (elems) |e| if (self.occursIn(target, e)) return true;
                return false;
            },
            .fn_mono => |f| {
                for (f.params) |p| if (self.occursIn(target, p)) return true;
                return self.occursIn(target, f.ret);
            },
            else => false,
        };
    }

    /// Rank-1 monotype unification (`τ1 ~ τ2`).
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
        if (mb == .type_var) {
            if (self.occursIn(mb.type_var, a)) return error.OccursCheck;
            self.vars.items[mb.type_var.index()] = a;
            return;
        }

        switch (ma) {
            .unit => if (mb != .unit) return error.TypeMismatch,
            .bool_ty => if (mb != .bool_ty) return error.TypeMismatch,
            .char_ty => if (mb != .char_ty) return error.TypeMismatch,
            .str_ty => if (mb != .str_ty) return error.TypeMismatch,
            .int_ty => |ia| switch (mb) {
                .int_ty => |ib| if (!ia.eql(ib)) return error.TypeMismatch,
                else => return error.TypeMismatch,
            },
            .type_param => |pa| switch (mb) {
                .type_param => |pb| if (pa.index != pb.index) return error.TypeMismatch,
                else => return error.TypeMismatch,
            },
            .named => |na| switch (mb) {
                .named => |nb| {
                    if (na.def != nb.def or na.args.len != nb.args.len) return error.TypeMismatch;
                    for (na.args, nb.args) |aa, ab| try self.unifyMono(aa, ab);
                },
                else => return error.TypeMismatch,
            },
            .ref_ty => |ra| switch (mb) {
                .ref_ty => |rb| {
                    if (ra.kind != rb.kind) return error.TypeMismatch;
                    try self.unifyMono(ra.inner, rb.inner);
                },
                else => return error.TypeMismatch,
            },
            .raw_ptr => |pa| switch (mb) {
                .raw_ptr => |pb| {
                    if (pa.is_mut != pb.is_mut) return error.TypeMismatch;
                    try self.unifyMono(pa.inner, pb.inner);
                },
                else => return error.TypeMismatch,
            },
            .slice => |sa| switch (mb) {
                .slice => |sb| try self.unifyMono(sa, sb),
                else => return error.TypeMismatch,
            },
            .array => |aa| switch (mb) {
                .array => |ab| {
                    if (aa.len != ab.len) return error.TypeMismatch;
                    try self.unifyMono(aa.elem, ab.elem);
                },
                else => return error.TypeMismatch,
            },
            .tuple => |ta| switch (mb) {
                .tuple => |tb| {
                    if (ta.len != tb.len) return error.TypeMismatch;
                    for (ta, tb) |ea, eb| try self.unifyMono(ea, eb);
                },
                else => return error.TypeMismatch,
            },
            .fn_mono => |fa| switch (mb) {
                .fn_mono => |fb| {
                    if (fa.is_unsafe != fb.is_unsafe or fa.kind != fb.kind or fa.callable != fb.callable or fa.params.len != fb.params.len) return error.TypeMismatch;
                    for (fa.params, fb.params) |pa, pb| try self.unifyMono(pa, pb);
                    try self.unifyMono(fa.ret, fb.ret);
                },
                .closure => |cid| {
                    const c = self.arena.getClosure(cid);
                    if (fa.params.len != c.param_types.len) return error.TypeMismatch;
                    if (fa.callable == .fn_ptr and (c.captures_view or c.capture_types.len > 0)) return error.TypeMismatch;
                    if (!closureFitsKind(c.kind, fa.kind)) return error.TypeMismatch;
                    for (fa.params, c.param_types) |pa, pb| try self.unifyMono(pa, pb);
                    try self.unifyMono(fa.ret, c.ret_type);
                },
                else => return error.TypeMismatch,
            },
            .closure => |cid| switch (mb) {
                .closure => |cb| if (cid != cb) return error.TypeMismatch,
                .fn_mono => try self.unifyMono(b, a),
                else => return error.TypeMismatch,
            },
            .assoc => |aa| switch (mb) {
                .assoc => |ab| {
                    if (aa.trait_id != ab.trait_id or aa.name != ab.name) return error.TypeMismatch;
                    try self.unifyMono(aa.self_ty, ab.self_ty);
                },
                else => return error.TypeMismatch,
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

fn closureFitsKind(actual: types.FnTraitKind, expected: types.FnTraitKind) bool {
    return switch (expected) {
        .fn_once => true,
        .fn_mut => actual != .fn_once,
        .fn_shared => actual == .fn_shared,
    };
}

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
    const ref_v2 = try arena.addMono(gpa, .{ .ref_ty = .{ .kind = .shared, .inner = v2 } });
    try std.testing.expectError(error.OccursCheck, u.unifyMono(v2, ref_v2));
}
