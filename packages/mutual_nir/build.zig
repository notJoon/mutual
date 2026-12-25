const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const base_mod = b.dependency("mutual_base", .{ .target = target, .optimize = optimize }).module("mutual_base");
    const syntax_mod = b.dependency("mutual_syntax", .{ .target = target, .optimize = optimize }).module("mutual_syntax");
    const types_mod = b.dependency("mutual_types", .{ .target = target, .optimize = optimize }).module("mutual_types");
    const resolve_mod = b.dependency("mutual_resolve", .{ .target = target, .optimize = optimize }).module("mutual_resolve");
    const sema_mod = b.dependency("mutual_sema", .{ .target = target, .optimize = optimize }).module("mutual_sema");

    const mod = b.addModule("mutual_nir", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "mutual_base", .module = base_mod },
            .{ .name = "mutual_syntax", .module = syntax_mod },
            .{ .name = "mutual_types", .module = types_mod },
            .{ .name = "mutual_resolve", .module = resolve_mod },
            .{ .name = "mutual_sema", .module = sema_mod },
        },
    });

    const tests = b.addTest(.{ .root_module = mod });
    b.step("test", "Run mutual_nir tests").dependOn(&b.addRunArtifact(tests).step);
}
