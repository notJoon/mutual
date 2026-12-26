const std = @import("std");

pub const OriginSlot = union(enum) {
    param: u16,
    content: u16, // Loans held by the view stored in the pointee.
    param_deref: struct {
        param: u16,
        fields: []const u16 = &.{},
        // Once an index or another dereference was folded away, composition must stop here.
        widened: bool = false,
    },

    pub fn pointee(param: u16, fields: []const u16) OriginSlot {
        return .{ .param_deref = .{ .param = param, .fields = fields } };
    }

    pub fn contains(bound: OriginSlot, slot: OriginSlot) bool {
        return switch (bound) {
            .param => |i| (slot == .param and slot.param == i) or (slot == .param_deref and slot.param_deref.param == i),
            .content => |i| slot == .content and slot.content == i,
            .param_deref => |p| slot == .param_deref and p.param == slot.param_deref.param and
                std.mem.startsWith(u16, slot.param_deref.fields, p.fields),
        };
    }

    pub fn eql(a: OriginSlot, b: OriginSlot) bool {
        return a.contains(b) and b.contains(a) and
            (a != .param_deref or a.param_deref.widened == b.param_deref.widened);
    }

    pub fn owned(self: OriginSlot, gpa: std.mem.Allocator) !OriginSlot {
        if (self != .param_deref) return self;
        var result = self;
        result.param_deref.fields = try gpa.dupe(u16, self.param_deref.fields);
        return result;
    }

    pub fn deinit(self: OriginSlot, gpa: std.mem.Allocator) void {
        if (self == .param_deref) gpa.free(self.param_deref.fields);
    }
};

/// Return origin entry with optional tuple component index and disjoint split flag.
pub const RetOrigin = struct {
    slot: OriginSlot,
    component: ?u16 = null,
    disjoint: bool = false,

    pub fn eql(a: RetOrigin, b: RetOrigin) bool {
        return a.component == b.component and a.disjoint == b.disjoint and a.slot.eql(b.slot);
    }

    pub fn owned(self: RetOrigin, gpa: std.mem.Allocator) !RetOrigin {
        return .{
            .slot = try self.slot.owned(gpa),
            .component = self.component,
            .disjoint = self.disjoint,
        };
    }

    pub fn deinit(self: RetOrigin, gpa: std.mem.Allocator) void {
        self.slot.deinit(gpa);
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

pub const InitTarget = union(enum) {
    out_param: u16,

    pub fn eql(a: InitTarget, b: InitTarget) bool {
        return a.out_param == b.out_param;
    }
};

/// Declared upper bound for a function (`from ...` clause).
pub const DeclaredBounds = struct {
    has_from_clause: bool = false,
    from_slots: []const RetOrigin = &.{},
};

/// Inter-procedural v0.1.0 function summary (3 components: `ret`, `flow`, `init`).
/// - Private functions expose their inferred `ret`, `flow`, `init`.
/// - `pub` functions, trait methods, `dyn`, `fn`, and `extern fn` expose ONLY their declared contract.
pub const FnSummary = struct {
    is_pub: bool = false,
    ret: std.ArrayList(RetOrigin) = .empty,
    flow: std.ArrayList(FlowPair) = .empty,
    /// Must-initialized `&out` targets upon all normal returns.
    /// `init_is_top` represents the vacuous top (universal set) for non-returning functions.
    init_is_top: bool = false,
    init: std.ArrayList(InitTarget) = .empty,
    declared: DeclaredBounds = .{},

    pub fn deinit(self: *FnSummary, gpa: std.mem.Allocator) void {
        for (self.ret.items) |r| r.deinit(gpa);
        for (self.flow.items) |pair| {
            pair.from.deinit(gpa);
            pair.to.deinit(gpa);
        }
        self.ret.deinit(gpa);
        self.flow.deinit(gpa);
        self.init.deinit(gpa);
    }

    pub fn clone(self: *const FnSummary, gpa: std.mem.Allocator) !FnSummary {
        var out: FnSummary = .{
            .is_pub = self.is_pub,
            .init_is_top = self.init_is_top,
            .declared = self.declared,
        };
        errdefer out.deinit(gpa);
        for (self.ret.items) |r| _ = try out.addRetOrigin(gpa, r);
        for (self.flow.items) |pair| _ = try out.addFlow(gpa, pair);
        try out.init.appendSlice(gpa, self.init.items);
        return out;
    }

    pub fn addRet(self: *FnSummary, gpa: std.mem.Allocator, slot: OriginSlot) !bool {
        return self.addRetOrigin(gpa, .{ .slot = slot });
    }

    pub fn addRetOrigin(self: *FnSummary, gpa: std.mem.Allocator, entry: RetOrigin) !bool {
        for (self.ret.items) |r| {
            if (r.eql(entry)) return false;
        }
        try self.ret.ensureUnusedCapacity(gpa, 1);
        self.ret.appendAssumeCapacity(try entry.owned(gpa));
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

    pub fn addInit(self: *FnSummary, gpa: std.mem.Allocator, t: InitTarget) !bool {
        for (self.init.items) |x| {
            if (x.eql(t)) return false;
        }
        try self.init.append(gpa, t);
        return true;
    }

    pub fn containsRet(self: *const FnSummary, slot: OriginSlot) bool {
        for (self.ret.items) |r| if (r.slot.eql(slot)) return true;
        return false;
    }

    pub fn containsFlow(self: *const FnSummary, pair: FlowPair) bool {
        for (self.flow.items) |p| if (p.eql(pair)) return true;
        return false;
    }

    pub fn containsInit(self: *const FnSummary, t: InitTarget) bool {
        if (self.init_is_top) return true;
        for (self.init.items) |x| if (x.eql(t)) return true;
        return false;
    }

    pub fn eql(a: *const FnSummary, b: *const FnSummary) bool {
        if (a.init_is_top != b.init_is_top) return false;
        if (a.ret.items.len != b.ret.items.len) return false;
        if (a.flow.items.len != b.flow.items.len) return false;
        if (a.init.items.len != b.init.items.len) return false;
        for (a.ret.items) |x| {
            var found = false;
            for (b.ret.items) |y| if (x.eql(y)) {
                found = true;
                break;
            };
            if (!found) return false;
        }
        for (a.flow.items) |x| if (!b.containsFlow(x)) return false;
        for (a.init.items) |x| if (!b.containsInit(x)) return false;
        return true;
    }
};
