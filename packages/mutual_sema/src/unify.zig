const std = @import("std");
const base = @import("mutual_base");
const types = @import("mutual_types");

const MonoTypeId = types.MonoTypeId;
const RhoTypeId = types.RhoTypeId;
const PolyTypeId = types.PolyTypeId;
const TypeVarId = types.TypeVarId;
const SkolemId = types.SkolemId;
const TypeArena = types.TypeArena;

pub const UnifyError = error{
    TypeMismatch,
    OccursCheck,
    SubsumptionFailed,
    SkolemEscape,
    OutOfMemory,
};

/// Predicative unification engine + shallow subsumption + skolemization (design doc p. 6-7).
/// Enforces predicativity by construction: unification variables ONLY map to `MonoTypeId`.
pub const SubstEntry = types.SubstEntry;

pub const Unifier = struct {
    gpa: std.mem.Allocator,
    arena: *TypeArena,
    /// Substitution map: TypeVarId.index() -> bound MonoTypeId (or null if unbound)
    vars: std.ArrayList(?MonoTypeId) = .empty,
    next_skolem: u32 = 0,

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

    pub fn freshSkolem(self: *Unifier) !SkolemId {
        const sid: SkolemId = @fromBackingInt(@intCast(self.next_skolem));
        self.next_skolem += 1;
        return sid;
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

    pub fn containsSkolem(self: *const Unifier, ty_id: MonoTypeId, sk: SkolemId) bool {
        const cur = self.resolveMono(ty_id);
        return switch (self.arena.getMono(cur)) {
            .skolem => |s| s == sk,
            .named => |n| {
                for (n.args) |a| if (self.containsSkolem(a, sk)) return true;
                return false;
            },
            .ref_ty => |r| self.containsSkolem(r.inner, sk),
            .raw_ptr => |p| self.containsSkolem(p.inner, sk),
            .slice => |s| self.containsSkolem(s, sk),
            .array => |a| self.containsSkolem(a.elem, sk),
            .tuple => |elems| {
                for (elems) |e| if (self.containsSkolem(e, sk)) return true;
                return false;
            },
            .fn_mono => |f| {
                for (f.params) |p| if (self.containsSkolem(p, sk)) return true;
                return self.containsSkolem(f.ret, sk);
            },
            else => false,
        };
    }

    pub fn checkSkolemEscape(self: *const Unifier, skolems: []const SkolemId, outside_types: []const MonoTypeId) UnifyError!void {
        for (skolems) |sk| {
            for (outside_types) |ty| {
                if (self.containsSkolem(ty, sk)) return error.SkolemEscape;
            }
        }
    }

    /// Predicative monotype unification (`τ1 ~ τ2`).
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
            .skolem => |sa| switch (mb) {
                .skolem => |sb| if (sa != sb) return error.TypeMismatch,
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
                    if (fa.is_unsafe != fb.is_unsafe or fa.params.len != fb.params.len) return error.TypeMismatch;
                    for (fa.params, fb.params) |pa, pb| try self.unifyMono(pa, pb);
                    try self.unifyMono(fa.ret, fb.ret);
                },
                else => return error.TypeMismatch,
            },
            .closure => |ca| switch (mb) {
                .closure => |cb| if (ca != cb) return error.TypeMismatch,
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

    pub fn substRho(self: *Unifier, id: RhoTypeId, map: []const SubstEntry) error{OutOfMemory}!RhoTypeId {
        if (map.len == 0) return id;
        return switch (self.arena.getRho(id)) {
            .mono => |m| try self.arena.addRho(self.gpa, .{ .mono = try self.substMono(m, map) }),
            .fn_rho => |f| blk: {
                var np = try self.gpa.alloc(PolyTypeId, f.params.len);
                defer self.gpa.free(np);
                for (f.params, 0..) |p, i| np[i] = try self.substPoly(p, map);
                const dup = try self.arena.dupeSlice(PolyTypeId, np);
                const nr = try self.substPoly(f.ret, map);
                break :blk try self.arena.addRho(self.gpa, .{ .fn_rho = .{
                    .callable_kind = f.callable_kind,
                    .fn_trait = f.fn_trait,
                    .params = dup,
                    .ret = nr,
                    .effect_markers = f.effect_markers,
                } });
            },
        };
    }

    pub fn substPoly(self: *Unifier, id: PolyTypeId, map: []const SubstEntry) error{OutOfMemory}!PolyTypeId {
        if (map.len == 0) return id;
        const p = self.arena.getPoly(id);
        return try self.arena.addPoly(self.gpa, .{
            .quantifiers = p.quantifiers,
            .body = try self.substRho(p.body, map),
        });
    }

    /// Instantiate top-level quantifiers of σ with fresh unification variables (predicative!).
    pub fn instantiate(self: *Unifier, poly_id: PolyTypeId) !RhoTypeId {
        const poly = self.arena.getPoly(poly_id);
        if (poly.quantifiers.len == 0) return poly.body;
        var map = try self.gpa.alloc(SubstEntry, poly.quantifiers.len);
        defer self.gpa.free(map);
        for (poly.quantifiers, 0..) |_, i| {
            map[i] = .{ .idx = @intCast(i), .repl = try self.freshVar() };
        }
        return try self.substRho(poly.body, map);
    }

    pub const Skolemized = struct {
        skolems: []SkolemId,
        rho: RhoTypeId,
    };

    /// Skolemize top-level quantifiers of σ with fresh skolem constants (shallow!).
    pub fn skolemizeShallow(self: *Unifier, poly_id: PolyTypeId) !Skolemized {
        const poly = self.arena.getPoly(poly_id);
        if (poly.quantifiers.len == 0) {
            return .{ .skolems = try self.gpa.alloc(SkolemId, 0), .rho = poly.body };
        }
        var skolems = try self.gpa.alloc(SkolemId, poly.quantifiers.len);
        errdefer self.gpa.free(skolems);
        var map = try self.gpa.alloc(SubstEntry, poly.quantifiers.len);
        defer self.gpa.free(map);
        for (poly.quantifiers, 0..) |_, i| {
            const sk = try self.freshSkolem();
            skolems[i] = sk;
            map[i] = .{ .idx = @intCast(i), .repl = try self.arena.addMono(self.gpa, .{ .skolem = sk }) };
        }
        const rho = try self.substRho(poly.body, map);
        return .{ .skolems = skolems, .rho = rho };
    }

    /// Shallow subsumption `actual <= expected` (GHC #287, design doc p. 6-7):
    /// Only strips top-level quantifiers; function arrows are INVARIANT (equality underneath).
    /// Rejects programs requiring hidden η-expansion (e.g. `forall a. (a -> Int)` vs `(forall a. a) -> Int`
    /// or `forall a b. a -> b -> a` vs `forall a. a -> forall b. b -> a`).
    pub fn subsumeShallow(self: *Unifier, actual: PolyTypeId, expected: PolyTypeId, env_types: []const MonoTypeId) UnifyError!void {
        const sk = try self.skolemizeShallow(expected);
        defer self.gpa.free(sk.skolems);

        const inst_rho = try self.instantiate(actual);
        try self.unifyRhoInvariant(inst_rho, sk.rho);
        try self.checkSkolemEscape(sk.skolems, env_types);
    }

    /// Invariant equality on rho-types beneath top-level quantifiers.
    pub fn unifyRhoInvariant(self: *Unifier, a_id: RhoTypeId, b_id: RhoTypeId) UnifyError!void {
        const ra = self.arena.getRho(a_id);
        const rb = self.arena.getRho(b_id);
        switch (ra) {
            .mono => |ma| switch (rb) {
                .mono => |mb| try self.unifyMono(ma, mb),
                .fn_rho => |fb| {
                    // Allow monomorphic fn_mono to match fn_rho with no higher-rank quantifiers
                    const resolved_ma = self.resolveMono(ma);
                    switch (self.arena.getMono(resolved_ma)) {
                        .fn_mono => |fa| {
                            if (fa.is_unsafe or fa.params.len != fb.params.len) return error.SubsumptionFailed;
                            for (fa.params, fb.params) |pa, pb_poly| {
                                const pb = self.arena.getPoly(pb_poly);
                                if (pb.quantifiers.len != 0) return error.SubsumptionFailed;
                                const pb_rho = self.arena.getRho(pb.body);
                                if (pb_rho != .mono) return error.SubsumptionFailed;
                                try self.unifyMono(pa, pb_rho.mono);
                            }
                            const rb_poly = self.arena.getPoly(fb.ret);
                            if (rb_poly.quantifiers.len != 0) return error.SubsumptionFailed;
                            const rb_rho = self.arena.getRho(rb_poly.body);
                            if (rb_rho != .mono) return error.SubsumptionFailed;
                            try self.unifyMono(fa.ret, rb_rho.mono);
                        },
                        .type_var => {
                            // Predicative: cannot bind mono type var to polymorphic fn_rho if any param/ret is poly
                            var params_m = try self.gpa.alloc(MonoTypeId, fb.params.len);
                            defer self.gpa.free(params_m);
                            for (fb.params, 0..) |pb_poly, i| {
                                const pb = self.arena.getPoly(pb_poly);
                                if (pb.quantifiers.len != 0) return error.SubsumptionFailed;
                                const pb_rho = self.arena.getRho(pb.body);
                                if (pb_rho != .mono) return error.SubsumptionFailed;
                                params_m[i] = pb_rho.mono;
                            }
                            const rb_poly = self.arena.getPoly(fb.ret);
                            if (rb_poly.quantifiers.len != 0) return error.SubsumptionFailed;
                            const rb_rho = self.arena.getRho(rb_poly.body);
                            if (rb_rho != .mono) return error.SubsumptionFailed;
                            const dup = try self.arena.dupeSlice(MonoTypeId, params_m);
                            const fn_m = try self.arena.addMono(self.gpa, .{ .fn_mono = .{ .params = dup, .ret = rb_rho.mono } });
                            try self.unifyMono(resolved_ma, fn_m);
                        },
                        else => return error.SubsumptionFailed,
                    }
                },
            },
            .fn_rho => |fa| switch (rb) {
                .mono => try self.unifyRhoInvariant(b_id, a_id),
                .fn_rho => |fb| {
                    if (fa.params.len != fb.params.len) return error.SubsumptionFailed;
                    // Invariant under arrows: quantifier counts MUST match (no deep skolemization!)
                    for (fa.params, fb.params) |pa, pb| {
                        try self.unifyPolyStrict(pa, pb);
                    }
                    try self.unifyPolyStrict(fa.ret, fb.ret);
                },
            },
        }
    }

    fn unifyPolyStrict(self: *Unifier, a_id: PolyTypeId, b_id: PolyTypeId) UnifyError!void {
        const pa = self.arena.getPoly(a_id);
        const pb = self.arena.getPoly(b_id);
        // Shallow subsumption: quantifiers inside function arrows must match identically
        if (pa.quantifiers.len != pb.quantifiers.len) return error.SubsumptionFailed;
        if (pa.quantifiers.len == 0) {
            try self.unifyRhoInvariant(pa.body, pb.body);
            return;
        }
        // Alpha-rename both with same fresh skolems and compare bodies
        var map = try self.gpa.alloc(SubstEntry, pa.quantifiers.len);
        defer self.gpa.free(map);
        for (pa.quantifiers, 0..) |_, i| {
            const sk = try self.freshSkolem();
            map[i] = .{ .idx = @intCast(i), .repl = try self.arena.addMono(self.gpa, .{ .skolem = sk }) };
        }
        const ra = try self.substRho(pa.body, map);
        const rb = try self.substRho(pb.body, map);
        try self.unifyRhoInvariant(ra, rb);
    }
};

test "Shallow subsumption accepts top-level instantiation and rejects deep quantifier shift & skolem escape" {
    const gpa = std.testing.allocator;
    var arena = try TypeArena.init(gpa);
    defer arena.deinit(gpa);
    var u = Unifier.init(gpa, &arena);
    defer u.deinit();

    // `for<A> fn(A) -> A` subsumes `fn(u32) -> u32`
    const tp0 = try arena.addMono(gpa, .{ .type_param = .{ .index = 0, .name = .empty } });
    const id_params = try arena.dupeSlice(MonoTypeId, &.{tp0});
    const id_mono = try arena.addMono(gpa, .{ .fn_mono = .{ .params = id_params, .ret = tp0 } });
    const id_rho = try arena.addRho(gpa, .{ .mono = id_mono });
    const q1 = try arena.dupeSlice(types.GenericParamDef, &.{.{ .name = .empty }});
    const id_poly = try arena.addPoly(gpa, .{ .quantifiers = q1, .body = id_rho });

    const u32_params = try arena.dupeSlice(MonoTypeId, &.{.u32_ty});
    const u32_fn = try arena.addMono(gpa, .{ .fn_mono = .{ .params = u32_params, .ret = .u32_ty } });
    const u32_poly = try arena.monoToPoly(gpa, u32_fn);
    try u.subsumeShallow(id_poly, u32_poly, &.{});

    // Deep quantifier shift rejected under shallow subsumption (GHC #287):
    // `for<A, B> fn(A) -> fn(B) -> A` vs `for<A> fn(A) -> (for<B> fn(B) -> A)`
    const tp1 = try arena.addMono(gpa, .{ .type_param = .{ .index = 1, .name = .empty } });
    const b_to_a_mono = try arena.addMono(gpa, .{ .fn_mono = .{ .params = try arena.dupeSlice(MonoTypeId, &.{tp1}), .ret = tp0 } });
    const inner_mono_poly = try arena.monoToPoly(gpa, b_to_a_mono);
    const a_poly = try arena.monoToPoly(gpa, tp0);
    const flat_rho = try arena.addRho(gpa, .{ .fn_rho = .{
        .callable_kind = .fn_ptr,
        .fn_trait = .fn_shared,
        .params = try arena.dupeSlice(PolyTypeId, &.{a_poly}),
        .ret = inner_mono_poly,
    } });
    const q2 = try arena.dupeSlice(types.GenericParamDef, &.{ .{ .name = .empty }, .{ .name = .empty } });
    const flat_poly = try arena.addPoly(gpa, .{ .quantifiers = q2, .body = flat_rho });

    const inner_quant_rho = try arena.addRho(gpa, .{ .mono = b_to_a_mono });
    const inner_quant_poly = try arena.addPoly(gpa, .{ .quantifiers = q1, .body = inner_quant_rho });
    const nested_rho = try arena.addRho(gpa, .{ .fn_rho = .{
        .callable_kind = .fn_ptr,
        .fn_trait = .fn_shared,
        .params = try arena.dupeSlice(PolyTypeId, &.{a_poly}),
        .ret = inner_quant_poly,
    } });
    const nested_poly = try arena.addPoly(gpa, .{ .quantifiers = q1, .body = nested_rho });

    try std.testing.expectError(error.SubsumptionFailed, u.subsumeShallow(flat_poly, nested_poly, &.{}));

    // Skolem escape check: trying to unify outer return var R with skolem Idx<B> fails!
    const sk = try u.freshSkolem();
    const sk_mono = try arena.addMono(gpa, .{ .skolem = sk });
    const ret_var = try u.freshVar();
    try u.unifyMono(ret_var, sk_mono);
    try std.testing.expectError(error.SkolemEscape, u.checkSkolemEscape(&.{sk}, &.{ret_var}));
}
