const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const opts = .{ .target = target, .optimize = optimize };
    const pkg_names = [_][]const u8{
        "mutual_base", "mutual_types", "mutual_syntax", "mutual_resolve", "mutual_sema",
        "mutual_nir",  "mutual_check", "mutual_interp", "mutual_mono",    "mutual_codegen",
    };
    var imports: [pkg_names.len]std.Build.Module.Import = undefined;
    inline for (pkg_names, 0..) |name, i| imports[i] = .{ .name = name, .module = b.dependency(name, opts).module(name) };

    const lib_mod = b.addModule("mutual", .{ .root_source_file = b.path("src/root.zig"), .target = target, .optimize = optimize, .imports = &imports });
    const exe = b.addExecutable(.{
        .name = "mutualc",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "mutual", .module = lib_mod }, imports[0], imports[5], imports[6], imports[7], imports[9] },
        }),
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    b.step("run", "Run the mutualc compiler CLI").dependOn(&run_cmd.step);

    const test_step = b.step("test", "Run all unit and end-to-end tests across all packages");
    const parity = b.step("test-native", "Compare interpreter and optimized native stdout (requires clang)");
    test_step.dependOn(parity);
    for ([_]struct { []const u8, []const u8 }{
        .{ "examples/scalar.mt", "42\n" },
        .{ "tests/scalar/short_circuit.mt", "true\n" },
        .{ "tests/scalar/wide.mt", "4294967338\n" },
        .{ "tests/scalar/signed.mt", "-128\n" },
        .{ "tests/scalar/borrow_call.mt", "42\n" },
    }) |case| {
        const interp = b.addRunArtifact(exe);
        interp.addArgs(&.{"run"});
        interp.addFileArg(b.path(case[0]));
        interp.expectStdOutEqual(case[1]);
        parity.dependOn(&interp.step);

        const emit = b.addRunArtifact(exe);
        emit.addArg("emit-llvm");
        emit.addFileArg(b.path(case[0]));
        emit.addArg("--standalone");
        const cc = b.addSystemCommand(&.{ "clang", "-O2", "-Wno-override-module", "-x", "ir" });
        cc.addFileArg(emit.captureStdOut(.{}));
        cc.addArg("-o");
        const native = std.Build.Step.Run.create(b, b.fmt("execute {s} natively", .{case[0]}));
        native.addFileArg(cc.addOutputFileArg("program"));
        native.expectStdOutEqual(case[1]);
        parity.dependOn(&native.step);
    }

    for (imports) |imp| test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = imp.module })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = lib_mod })).step);
}
