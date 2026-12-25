const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const base_dep = b.dependency("mutual_base", .{
        .target = target,
        .optimize = optimize,
    });
    const base_mod = base_dep.module("mutual_base");

    const mod = b.addModule("mutual_syntax", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "mutual_base", .module = base_mod },
        },
    });

    const tests = b.addTest(.{
        .root_module = mod,
    });
    const run_tests = b.addRunArtifact(tests);
    b.step("test", "Run mutual_syntax tests").dependOn(&run_tests.step);
}
