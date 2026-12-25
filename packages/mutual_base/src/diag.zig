const std = @import("std");
const span_mod = @import("span.zig");
const Span = span_mod.Span;
const SourceMap = span_mod.SourceMap;

pub const Severity = enum {
    @"error",
    warning,
    note,
};

pub const DiagCode = enum {
    // Stage 1: Syntax & Resolve
    syntax_error,
    unsupported_feature,
    unresolved_name,
    duplicate_definition,
    missing_signature,

    // Stage 2 & 3: Sema / Typecheck
    type_mismatch,
    skolem_escape,
    subsumption_error,
    trait_not_implemented,
    orphan_impl,
    overlapping_impl,
    escape_violation,
    unsafe_required,
    non_exhaustive_match,
    closure_capture_error,

    // Stage 5: Borrow & Assignment Checker
    use_of_moved_value,
    linear_not_consumed,
    out_param_uninit,
    mut_ref_uninit_on_return,
    borrow_conflict,
    dangling_return_view,
    origin_bound_violation,
    global_interference,
    late_static_uninit,

    // Stage 6: Markers & API Lock
    effect_marker_violation,
    interrupt_effect_violation,
    summary_upper_bound_violation,
    api_breaking_change,

    // Stage 7: Monomorphization
    polymorphic_recursion_requires_dyn,

    // Stage 9: Link-time Context Root Check
    context_data_race,
    static_not_share,
    late_static_multiple_init,
    late_static_uninit_at_irq_enable,
};

pub const Diagnostic = struct {
    severity: Severity,
    code: DiagCode,
    span: Span,
    message: []const u8,
};

pub const DiagnosticBag = struct {
    items: std.ArrayList(Diagnostic) = .empty,

    pub fn deinit(self: *DiagnosticBag, gpa: std.mem.Allocator) void {
        for (self.items.items) |d| gpa.free(d.message);
        self.items.deinit(gpa);
    }

    pub fn add(
        self: *DiagnosticBag,
        gpa: std.mem.Allocator,
        severity: Severity,
        code: DiagCode,
        sp: Span,
        comptime fmt: []const u8,
        args: anytype,
    ) !void {
        const msg = try std.fmt.allocPrint(gpa, fmt, args);
        errdefer gpa.free(msg);
        try self.items.append(gpa, .{
            .severity = severity,
            .code = code,
            .span = sp,
            .message = msg,
        });
    }

    pub fn addError(
        self: *DiagnosticBag,
        gpa: std.mem.Allocator,
        code: DiagCode,
        sp: Span,
        comptime fmt: []const u8,
        args: anytype,
    ) !void {
        try self.add(gpa, .@"error", code, sp, fmt, args);
    }

    pub fn hasErrors(self: *const DiagnosticBag) bool {
        for (self.items.items) |d| {
            if (d.severity == .@"error") return true;
        }
        return false;
    }

    pub fn hasCode(self: *const DiagnosticBag, code: DiagCode) bool {
        for (self.items.items) |d| {
            if (d.code == code) return true;
        }
        return false;
    }

    pub fn errorCount(self: *const DiagnosticBag) usize {
        var n: usize = 0;
        for (self.items.items) |d| {
            if (d.severity == .@"error") n += 1;
        }
        return n;
    }

    pub fn formatAll(
        self: *const DiagnosticBag,
        gpa: std.mem.Allocator,
        sm: ?*const SourceMap,
    ) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        for (self.items.items) |d| {
            const sev_str = switch (d.severity) {
                .@"error" => "error",
                .warning => "warning",
                .note => "note",
            };
            if (sm) |source_map| {
                if (source_map.get(d.span.file)) |file| {
                    const lc = file.lineCol(d.span.start);
                    const line = try std.fmt.allocPrint(
                        gpa,
                        "{s}:{d}:{d}: {s}[{s}]: {s}\n",
                        .{ file.path, lc.line, lc.col, sev_str, @tagName(d.code), d.message },
                    );
                    defer gpa.free(line);
                    try out.appendSlice(gpa, line);
                    continue;
                }
            }
            const line = try std.fmt.allocPrint(
                gpa,
                "{s}[{s}]: {s}\n",
                .{ sev_str, @tagName(d.code), d.message },
            );
            defer gpa.free(line);
            try out.appendSlice(gpa, line);
        }
        return out.toOwnedSlice(gpa);
    }
};

test "DiagnosticBag records and formats diagnostics" {
    const gpa = std.testing.allocator;
    var bag: DiagnosticBag = .{};
    defer bag.deinit(gpa);

    try bag.addError(gpa, .borrow_conflict, Span.dummy, "conflict on `{s}`", .{"v"});
    try std.testing.expect(bag.hasErrors());
    try std.testing.expect(bag.hasCode(.borrow_conflict));
    const rendered = try bag.formatAll(gpa, null);
    defer gpa.free(rendered);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "borrow_conflict") != null);
}
