const std = @import("std");
const base = @import("mutual_base");
const ta = @import("type_algebra.zig");

const SymbolId = base.SymbolId;
const StaticId = ta.StaticId;
const TraitDefId = ta.TraitDefId;
const EffectSet = ta.EffectSet;
const EffectMarkers = ta.EffectMarkers;

pub const OriginSlot = union(enum) {
    param: u16,
    content: u16, // Loans held by the view stored in the pointee.
    param_deref: struct {
        param: u16,
        fields: []const u16 = &.{},
        // Once an index or another dereference was folded away, composition must stop here.
        widened: bool = false,
    },
    static_place: StaticId,

    pub fn pointee(param: u16, fields: []const u16) OriginSlot {
        return .{ .param_deref = .{ .param = param, .fields = fields } };
    }

    pub fn contains(bound: OriginSlot, slot: OriginSlot) bool {
        return switch (bound) {
            .param => |i| (slot == .param and slot.param == i) or (slot == .param_deref and slot.param_deref.param == i),
            .content => |i| slot == .content and slot.content == i,
            .static_place => |id| slot == .static_place and slot.static_place == id,
            .param_deref => |p| slot == .param_deref and p.param == slot.param_deref.param and
                std.mem.startsWith(u16, slot.param_deref.fields, p.fields),
        };
    }

    pub fn eql(a: OriginSlot, b: OriginSlot) bool {
        return a.contains(b) and b.contains(a) and
            (a != .param_deref or a.param_deref.widened == b.param_deref.widened);
    }

    fn owned(self: OriginSlot, gpa: std.mem.Allocator) !OriginSlot {
        if (self != .param_deref) return self;
        var result = self;
        result.param_deref.fields = try gpa.dupe(u16, self.param_deref.fields);
        return result;
    }

    fn deinit(self: OriginSlot, gpa: std.mem.Allocator) void {
        if (self == .param_deref) gpa.free(self.param_deref.fields);
    }
};

test "origin bounds contain only descendants of the same pointee" {
    const header = OriginSlot.pointee(0, &.{1});
    const title = OriginSlot.pointee(0, &.{ 1, 2 });
    try std.testing.expect(header.contains(title));
    try std.testing.expect(!title.contains(header));
    try std.testing.expect(!header.contains(OriginSlot.pointee(1, &.{1})));
    try std.testing.expect(!header.eql(title));
}

pub const FlowPair = struct {
    from: OriginSlot,
    to: OriginSlot,

    pub fn eql(a: FlowPair, b: FlowPair) bool {
        return a.from.eql(b.from) and a.to.eql(b.to);
    }
};

pub const CallSlot = union(enum) {
    fn_param: u16,
    trait_method: struct {
        trait_id: TraitDefId,
        method_name: SymbolId,
    },

    pub fn eql(a: CallSlot, b: CallSlot) bool {
        return switch (a) {
            .fn_param => |pa| switch (b) {
                .fn_param => |pb| pa == pb,
                else => false,
            },
            .trait_method => |ta_m| switch (b) {
                .trait_method => |tb_m| ta_m.trait_id == tb_m.trait_id and ta_m.method_name == tb_m.method_name,
                else => false,
            },
        };
    }
};

pub const InitTarget = union(enum) {
    late_static: StaticId,
    out_param: u16,

    pub fn eql(a: InitTarget, b: InitTarget) bool {
        return switch (a) {
            .late_static => |sa| switch (b) {
                .late_static => |sb| sa == sb,
                else => false,
            },
            .out_param => |pa| switch (b) {
                .out_param => |pb| pa == pb,
                else => false,
            },
        };
    }
};

/// Declared upper bound for a function (from(...) / uses(...) / effect markers).
pub const DeclaredBounds = struct {
    has_from_clause: bool = false,
    from_slots: []const OriginSlot = &.{},
    has_uses_clause: bool = false,
    uses_statics: []const StaticId = &.{},
    effect_markers: EffectMarkers = .{},
};

/// Complete inter-procedural function summary (design doc p. 10-12).
/// May components (`ret`, `flow`, `rd`, `wr`, `fx`, `calls`) converge upward (least fixpoint).
/// Must component (`init`) converges downward (greatest fixpoint).
pub const FnSummary = struct {
    is_pub: bool = false,
    ret: std.ArrayList(OriginSlot) = .empty,
    flow: std.ArrayList(FlowPair) = .empty,
    requires_init: std.ArrayList(StaticId) = .empty,
    rd: std.ArrayList(StaticId) = .empty,
    wr: std.ArrayList(StaticId) = .empty,
    fx: EffectSet = EffectSet.empty,
    calls: std.ArrayList(CallSlot) = .empty,
    /// Must-initialized targets upon all normal returns.
    /// `init_is_top` represents the vacuous top (universal set) for non-returning functions.
    init_is_top: bool = false,
    init: std.ArrayList(InitTarget) = .empty,
    declared: DeclaredBounds = .{},

    pub fn deinit(self: *FnSummary, gpa: std.mem.Allocator) void {
        for (self.ret.items) |s| s.deinit(gpa);
        for (self.flow.items) |pair| {
            pair.from.deinit(gpa);
            pair.to.deinit(gpa);
        }
        self.ret.deinit(gpa);
        self.flow.deinit(gpa);
        self.requires_init.deinit(gpa);
        self.rd.deinit(gpa);
        self.wr.deinit(gpa);
        self.calls.deinit(gpa);
        self.init.deinit(gpa);
    }

    pub fn clone(self: *const FnSummary, gpa: std.mem.Allocator) !FnSummary {
        var out: FnSummary = .{
            .is_pub = self.is_pub,
            .fx = self.fx,
            .init_is_top = self.init_is_top,
            .declared = self.declared,
        };
        errdefer out.deinit(gpa);
        for (self.ret.items) |s| _ = try out.addRet(gpa, s);
        for (self.flow.items) |pair| _ = try out.addFlow(gpa, pair);
        try out.requires_init.appendSlice(gpa, self.requires_init.items);
        try out.rd.appendSlice(gpa, self.rd.items);
        try out.wr.appendSlice(gpa, self.wr.items);
        try out.calls.appendSlice(gpa, self.calls.items);
        try out.init.appendSlice(gpa, self.init.items);
        return out;
    }

    pub fn addRet(self: *FnSummary, gpa: std.mem.Allocator, slot: OriginSlot) !bool {
        for (self.ret.items) |s| {
            if (s.eql(slot)) return false;
        }
        try self.ret.ensureUnusedCapacity(gpa, 1);
        self.ret.appendAssumeCapacity(try slot.owned(gpa));
        return true;
    }

    pub fn addFlow(self: *FnSummary, gpa: std.mem.Allocator, pair: FlowPair) !bool {
        for (self.flow.items) |p| {
            if (p.eql(pair)) return false;
        }
        try self.flow.ensureUnusedCapacity(gpa, 1);
        const from = try pair.from.owned(gpa);
        errdefer from.deinit(gpa);
        self.flow.appendAssumeCapacity(.{ .from = from, .to = try pair.to.owned(gpa) });
        return true;
    }

    pub fn addRd(self: *FnSummary, gpa: std.mem.Allocator, sid: StaticId) !bool {
        for (self.rd.items) |s| {
            if (s == sid) return false;
        }
        try self.rd.append(gpa, sid);
        return true;
    }

    pub fn addWr(self: *FnSummary, gpa: std.mem.Allocator, sid: StaticId) !bool {
        for (self.wr.items) |s| {
            if (s == sid) return false;
        }
        try self.wr.append(gpa, sid);
        return true;
    }

    pub fn addCall(self: *FnSummary, gpa: std.mem.Allocator, cs: CallSlot) !bool {
        for (self.calls.items) |c| {
            if (c.eql(cs)) return false;
        }
        try self.calls.append(gpa, cs);
        return true;
    }

    pub fn addInit(self: *FnSummary, gpa: std.mem.Allocator, t: InitTarget) !bool {
        for (self.init.items) |x| {
            if (x.eql(t)) return false;
        }
        try self.init.append(gpa, t);
        return true;
    }

    pub fn addFx(self: *FnSummary, fx: EffectSet) bool {
        const next = self.fx.unionWith(fx);
        if (next.eql(self.fx)) return false;
        self.fx = next;
        return true;
    }

    pub fn containsRet(self: *const FnSummary, slot: OriginSlot) bool {
        for (self.ret.items) |s| if (s.eql(slot)) return true;
        return false;
    }

    pub fn containsFlow(self: *const FnSummary, pair: FlowPair) bool {
        for (self.flow.items) |p| if (p.eql(pair)) return true;
        return false;
    }

    pub fn containsRd(self: *const FnSummary, sid: StaticId) bool {
        for (self.rd.items) |s| if (s == sid) return true;
        return false;
    }

    pub fn containsWr(self: *const FnSummary, sid: StaticId) bool {
        for (self.wr.items) |s| if (s == sid) return true;
        return false;
    }

    pub fn containsCall(self: *const FnSummary, slot: CallSlot) bool {
        for (self.calls.items) |x| if (x.eql(slot)) return true;
        return false;
    }

    pub fn containsInit(self: *const FnSummary, t: InitTarget) bool {
        if (self.init_is_top) return true;
        for (self.init.items) |x| if (x.eql(t)) return true;
        return false;
    }

    /// Pure const-evaluable function check (design doc p. 13):
    /// fx, rd, wr are all empty.
    pub fn isConstEvaluable(self: *const FnSummary) bool {
        return self.fx.isEmpty() and self.rd.items.len == 0 and self.wr.items.len == 0;
    }

    pub fn eql(a: *const FnSummary, b: *const FnSummary) bool {
        if (!a.fx.eql(b.fx)) return false;
        if (a.init_is_top != b.init_is_top) return false;
        if (a.ret.items.len != b.ret.items.len) return false;
        if (a.flow.items.len != b.flow.items.len) return false;
        if (!std.mem.eql(StaticId, a.requires_init.items, b.requires_init.items)) return false;
        if (a.rd.items.len != b.rd.items.len) return false;
        if (a.wr.items.len != b.wr.items.len) return false;
        if (a.calls.items.len != b.calls.items.len) return false;
        if (a.init.items.len != b.init.items.len) return false;
        for (a.calls.items) |x| if (!b.containsCall(x)) return false;
        for (a.ret.items) |x| if (!b.containsRet(x)) return false;
        for (a.flow.items) |x| if (!b.containsFlow(x)) return false;
        for (a.rd.items) |x| if (!b.containsRd(x)) return false;
        for (a.wr.items) |x| if (!b.containsWr(x)) return false;
        for (a.init.items) |x| if (!b.containsInit(x)) return false;
        return true;
    }
};

pub const ApiCompatibility = enum {
    compatible,
    may_expanded,
    must_shrunk,
};

/// Module interface API lock rule (design doc p. 12):
/// Between releases, if a `pub` function's `may` components grow or `must` shrinks,
/// report an API breaking change!
pub fn checkApiLock(locked: *const FnSummary, current: *const FnSummary) ApiCompatibility {
    // May components must satisfy current <= locked
    if (!current.fx.isSubsetOf(locked.fx)) return .may_expanded;
    for (current.ret.items) |s| {
        for (locked.ret.items) |bound| {
            if (bound.contains(s)) break;
        } else return .may_expanded;
    }
    for (current.flow.items) |p| {
        if (!locked.containsFlow(p)) return .may_expanded;
    }
    for (current.requires_init.items) |sid| if (std.mem.indexOfScalar(StaticId, locked.requires_init.items, sid) == null) return .may_expanded;
    for (current.rd.items) |r| {
        if (!locked.containsRd(r)) return .may_expanded;
    }
    for (current.wr.items) |w| {
        if (!locked.containsWr(w)) return .may_expanded;
    }
    for (current.calls.items) |x| if (!locked.containsCall(x)) return .may_expanded;
    // Must component (`init`) must satisfy locked <= current (must not shrink!)
    if (locked.init_is_top and !current.init_is_top) return .must_shrunk;
    for (locked.init.items) |t| {
        if (!current.containsInit(t)) return .must_shrunk;
    }
    return .compatible;
}

test "API lock detects may expansion and must shrinkage" {
    const gpa = std.testing.allocator;
    var locked: FnSummary = .{ .is_pub = true };
    defer locked.deinit(gpa);
    _ = try locked.addRet(gpa, .{ .param = 0 });
    _ = try locked.addInit(gpa, .{ .out_param = 0 });

    var cur_ok = try locked.clone(gpa);
    defer cur_ok.deinit(gpa);
    try std.testing.expectEqual(ApiCompatibility.compatible, checkApiLock(&locked, &cur_ok));

    var cur_expanded = try locked.clone(gpa);
    defer cur_expanded.deinit(gpa);
    _ = cur_expanded.addFx(.{ .alloc = true });
    try std.testing.expectEqual(ApiCompatibility.may_expanded, checkApiLock(&locked, &cur_expanded));

    var cur_shrunk: FnSummary = .{ .is_pub = true };
    defer cur_shrunk.deinit(gpa);
    _ = try cur_shrunk.addRet(gpa, .{ .param = 0 });
    try std.testing.expectEqual(ApiCompatibility.must_shrunk, checkApiLock(&locked, &cur_shrunk));
}
