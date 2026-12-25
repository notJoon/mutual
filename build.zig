const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const opts = .{ .target = target, .optimize = optimize };
    const m_base = b.dependency("mutual_base", opts).module("mutual_base");
    const m_types = b.dependency("mutual_types", opts).module("mutual_types");
    const m_syntax = b.dependency("mutual_syntax", opts).module("mutual_syntax");
    const m_resolve = b.dependency("mutual_resolve", opts).module("mutual_resolve");
    const m_sema = b.dependency("mutual_sema", opts).module("mutual_sema");
    const m_nir = b.dependency("mutual_nir", opts).module("mutual_nir");
    const m_check = b.dependency("mutual_check", opts).module("mutual_check");
    const m_interp = b.dependency("mutual_interp", opts).module("mutual_interp");
    const m_mono = b.dependency("mutual_mono", opts).module("mutual_mono");
    const m_codegen = b.dependency("mutual_codegen", opts).module("mutual_codegen");
    const m_link = b.dependency("mutual_link", opts).module("mutual_link");

    const all_imports: []const std.Build.Module.Import = &.{
        .{ .name = "mutual_base", .module = m_base },
        .{ .name = "mutual_types", .module = m_types },
        .{ .name = "mutual_syntax", .module = m_syntax },
        .{ .name = "mutual_resolve", .module = m_resolve },
        .{ .name = "mutual_sema", .module = m_sema },
        .{ .name = "mutual_nir", .module = m_nir },
        .{ .name = "mutual_check", .module = m_check },
        .{ .name = "mutual_interp", .module = m_interp },
        .{ .name = "mutual_mono", .module = m_mono },
        .{ .name = "mutual_codegen", .module = m_codegen },
        .{ .name = "mutual_link", .module = m_link },
    };

    const lib_mod = b.addModule("mutual", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = all_imports,
    });

    const exe = b.addExecutable(.{
        .name = "mutualc",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "mutual", .module = lib_mod },
                .{ .name = "mutual_base", .module = m_base },
                .{ .name = "mutual_nir", .module = m_nir },
                .{ .name = "mutual_check", .module = m_check },
                .{ .name = "mutual_interp", .module = m_interp },
                .{ .name = "mutual_codegen", .module = m_codegen },
            },
        }),
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    b.step("run", "Run the mutualc compiler CLI").dependOn(&run_cmd.step);

    // Master test step: runs unit tests for ALL 11 layer packages + root E2E suite!
    const test_step = b.step("test", "Run all unit and end-to-end tests across all packages");

    // Run the compiler output through an independent optimizing LLVM toolchain.
    const parity = b.step("test-native", "Compare interpreter and optimized native stdout (requires clang)");
    test_step.dependOn(parity);
    for ([_]struct { []const u8, []const u8 }{
        .{ "examples/scalar.mt", "42\n" },
        .{ "tests/scalar/short_circuit.mt", "true\n" },
        .{ "tests/scalar/wide.mt", "4294967338\n" },
        .{ "tests/scalar/signed.mt", "-128\n" },
        .{ "tests/scalar/borrow_call.mt", "42\n" },
    }) |case| {
        const interpreted = b.addRunArtifact(exe);
        interpreted.addArg("run");
        interpreted.addFileArg(b.path(case[0]));
        interpreted.expectStdOutEqual(case[1]);
        parity.dependOn(&interpreted.step);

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

    const pkg_modules = [_]*std.Build.Module{
        m_base,
        m_types,
        m_syntax,
        m_resolve,
        m_sema,
        m_nir,
        m_check,
        m_interp,
        m_mono,
        m_codegen,
        m_link,
        lib_mod,
    };
    for (pkg_modules) |mod| {
        const t = b.addTest(.{ .root_module = mod });
        const run_t = b.addRunArtifact(t);
        test_step.dependOn(&run_t.step);
    }
}
