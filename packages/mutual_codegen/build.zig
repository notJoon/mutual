const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const base_mod = b.dependency("mutual_base", .{ .target = target, .optimize = optimize }).module("mutual_base");
    const types_mod = b.dependency("mutual_types", .{ .target = target, .optimize = optimize }).module("mutual_types");
    const nir_mod = b.dependency("mutual_nir", .{ .target = target, .optimize = optimize }).module("mutual_nir");
    const mono_mod = b.dependency("mutual_mono", .{ .target = target, .optimize = optimize }).module("mutual_mono");

    const mod = b.addModule("mutual_codegen", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "mutual_base", .module = base_mod },
            .{ .name = "mutual_types", .module = types_mod },
            .{ .name = "mutual_nir", .module = nir_mod },
            .{ .name = "mutual_mono", .module = mono_mod },
        },
    });

    const tests = b.addTest(.{ .root_module = mod });
    b.step("test", "Run mutual_codegen tests").dependOn(&b.addRunArtifact(tests).step);
}
