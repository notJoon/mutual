const std = @import("std");
const span_mod = @import("span.zig");
const Span = span_mod.Span;
const SourceMap = span_mod.SourceMap;

pub const Severity = enum { @"error", warning, note };

pub const DiagCode = enum {
    syntax_error,
    unsupported_feature,
    unresolved_name,
    duplicate_definition,
    missing_signature,
    type_mismatch,
    trait_not_implemented,
    orphan_impl,
    overlapping_impl,
    escape_violation,
    unsafe_required,
    non_exhaustive_match,
    closure_capture_error,
    invalid_named_argument,
    private_field_in_from,
    static_not_share,
    use_of_moved_value,
    linear_not_consumed,
    out_param_uninit,
    mut_ref_uninit_on_return,
    borrow_conflict,
    dangling_return_view,
    origin_bound_violation,
    polymorphic_recursion_requires_dyn,
};

pub const Diagnostic = struct { severity: Severity, code: DiagCode, span: Span, message: []const u8 };

pub const DiagnosticBag = struct {
    items: std.ArrayList(Diagnostic) = .empty,

    pub fn deinit(self: *DiagnosticBag, gpa: std.mem.Allocator) void {
        for (self.items.items) |d| gpa.free(d.message);
        self.items.deinit(gpa);
    }

    pub fn add(self: *DiagnosticBag, gpa: std.mem.Allocator, severity: Severity, code: DiagCode, sp: Span, comptime fmt: []const u8, args: anytype) !void {
        const msg = try std.fmt.allocPrint(gpa, fmt, args);
        errdefer gpa.free(msg);
        try self.items.append(gpa, .{ .severity = severity, .code = code, .span = sp, .message = msg });
    }

    pub fn addError(self: *DiagnosticBag, gpa: std.mem.Allocator, code: DiagCode, sp: Span, comptime fmt: []const u8, args: anytype) !void {
        try self.add(gpa, .@"error", code, sp, fmt, args);
    }

    pub fn hasErrors(self: *const DiagnosticBag) bool {
        return self.errorCount() > 0;
    }

    pub fn hasCode(self: *const DiagnosticBag, code: DiagCode) bool {
        for (self.items.items) |d| if (d.code == code) return true;
        return false;
    }

    pub fn errorCount(self: *const DiagnosticBag) usize {
        var n: usize = 0;
        for (self.items.items) |d| if (d.severity == .@"error") {
            n += 1;
        };
        return n;
    }

    pub fn formatAll(self: *const DiagnosticBag, gpa: std.mem.Allocator, sm: ?*const SourceMap) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        for (self.items.items) |d| {
            if (sm) |source_map| if (source_map.get(d.span.file)) |file| {
                const lc = file.lineCol(d.span.start);
                try out.print(gpa, "{s}:{d}:{d}: ", .{ file.path, lc.line, lc.col });
            };
            try out.print(gpa, "{s}[{s}]: {s}\n", .{ @tagName(d.severity), @tagName(d.code), d.message });
        }
        return out.toOwnedSlice(gpa);
    }
};

test "DiagnosticBag records and formats diagnostics" {
    const gpa = std.testing.allocator;
    var bag: DiagnosticBag = .{};
    defer bag.deinit(gpa);
    try bag.addError(gpa, .borrow_conflict, Span.dummy, "conflict on `{s}`", .{"v"});
    try std.testing.expect(bag.hasErrors() and bag.hasCode(.borrow_conflict));
    const rendered = try bag.formatAll(gpa, null);
    defer gpa.free(rendered);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "borrow_conflict") != null);
}
