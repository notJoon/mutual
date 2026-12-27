const std = @import("std");
const Io = std.Io;
const mutual = @import("mutual");

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    var args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len > 3 and std.mem.eql(u8, args[args.len - 1], "--trace")) {
        mutual.base.trace.enabled = true;
        args = args[0 .. args.len - 1];
    }
    var buf: [4096]u8 = undefined;
    // Streaming, not positional: with `>>` or `(a; mutualc ...) > f` output must append.
    var fw: Io.File.Writer = .initStreaming(.stdout(), init.io, &buf);
    const stdout = &fw.interface;

    if (args.len < 3) {
        try stdout.writeAll("mutualc v0.1.0 — Mutual Language Compiler\nUsage:\n  mutualc check <file.mt>\n  mutualc emit-summary <file.mt>\n  mutualc emit-nir <file.mt>\n  mutualc emit-llvm <file.mt> [--standalone]\n  mutualc run <file.mt>\n  mutualc oracle <file.mt>   (experiments: borrow-check verdict, then run the interpreter anyway)\nAppend --trace to log suspected soundness holes to stderr.\n");
        return stdout.flush();
    }
    const cmd = args[1];
    const path = args[2];
    const standalone = args.len == 4 and std.mem.eql(u8, cmd, "emit-llvm") and std.mem.eql(u8, args[3], "--standalone");
    if (args.len > 3 and std.mem.endsWith(u8, args[3], ".mt")) {
        try stdout.writeAll("error[unsupported_feature] multiple modules are deferred to v0.2\n");
        try stdout.flush();
        std.process.exit(1);
    }
    if (args.len != 3 and !standalone) return error.InvalidArguments;
    const source = try Io.Dir.cwd().readFileAlloc(init.io, path, gpa, .limited(16 * 1024 * 1024));
    defer gpa.free(source);

    var cu = try mutual.CompileUnit.init(gpa);
    defer cu.deinit(gpa);
    const out_mode: mutual.pipeline.Output = if (standalone) .standalone else if (std.mem.eql(u8, cmd, "emit-llvm")) .llvm else if (std.mem.eql(u8, cmd, "run")) .interpreter else if (std.mem.eql(u8, cmd, "oracle")) .oracle else .analysis;
    try cu.compile(gpa, path, source, out_mode);

    if (cu.diags.hasErrors()) {
        const msg = try cu.diags.formatAll(gpa, &cu.source_map);
        defer gpa.free(msg);
        try stdout.writeAll(msg);
        try stdout.flush();
        std.process.exit(1);
    }

    if (std.mem.eql(u8, cmd, "oracle")) {
        // Line 1: static verdict (OK or the check-stage codes). Line 2: dynamic result.
        var any = false;
        try stdout.writeAll("check:");
        for (cu.diags.items.items) |d| if (d.severity == .warning) {
            try stdout.print(" {s}", .{@tagName(d.code)});
            any = true;
        };
        if (!any) try stdout.writeAll(" OK");
        try stdout.writeAll("\nrun: ");
        const v = cu.runMainInterp(gpa, 1_000_000) catch |err| {
            try stdout.print("{s}\n", .{@errorName(err)});
            return stdout.flush();
        };
        try printValue(stdout, &cu, v);
        return stdout.flush();
    }
    if (std.mem.eql(u8, cmd, "check")) {
        try stdout.print("OK: {s} passed all 8 stages ({d} functions checked)\n", .{ path, cu.nir_mod.?.fns.items.len });
    } else if (std.mem.eql(u8, cmd, "emit-summary")) {
        try mutual.pipeline.summary.emit(&cu, gpa, stdout);
    } else if (std.mem.eql(u8, cmd, "emit-nir")) {
        const txt = try mutual.nir.formatNirModule(gpa, &cu.nir_mod.?, &cu.interner);
        defer gpa.free(txt);
        try stdout.writeAll(txt);
    } else if (std.mem.eql(u8, cmd, "emit-llvm")) {
        try stdout.writeAll(cu.llvm_art.?.ir_text);
        if (standalone) try writeNativeEntry(stdout, cu.mainType());
    } else if (std.mem.eql(u8, cmd, "run")) {
        const val = cu.runMainInterp(gpa, 1_000_000) catch |err| {
            try stdout.print("{s}: interpreter error: {s}\n", .{ path, @errorName(err) });
            try stdout.flush();
            std.process.exit(1);
        };
        try printValue(stdout, &cu, val);
    } else {
        try stdout.print("Unknown command: {s}\n", .{cmd});
        try stdout.flush();
        std.process.exit(1);
    }
    try stdout.flush();
}

fn writeNativeEntry(out: *Io.Writer, ret: mutual.types.MonoType) !void {
    const fmt: []const u8 = switch (ret) {
        .int_ty => |it| if (it.signed) "%lld" else "%llu",
        .bool_ty => "%s",
        .unit => "()",
        else => unreachable,
    };
    try out.print("\n@.mutual.fmt = private constant [{d} x i8] c\"{s}\\0A\\00\"\ndeclare i32 @printf(ptr, ...)\n", .{ fmt.len + 2, fmt });
    if (ret == .bool_ty) try out.writeAll("@.mutual.true = private constant [5 x i8] c\"true\\00\"\n@.mutual.false = private constant [6 x i8] c\"false\\00\"\n");
    try out.writeAll("define i32 @main() {\n");
    switch (ret) {
        .int_ty => |it| {
            try out.print("  %v = call i{d} @.mutual.main()\n", .{it.bits});
            if (it.bits < 64) try out.print("  %w = {s} i{d} %v to i64\n", .{ if (it.signed) "sext" else "zext", it.bits });
            try out.print("  call i32 (ptr, ...) @printf(ptr @.mutual.fmt, i64 %{s})\n", .{if (it.bits < 64) "w" else "v"});
        },
        .bool_ty => try out.writeAll("  %v = call i1 @.mutual.main()\n  %s = select i1 %v, ptr @.mutual.true, ptr @.mutual.false\n  call i32 (ptr, ...) @printf(ptr @.mutual.fmt, ptr %s)\n"),
        .unit => try out.writeAll("  call void @.mutual.main()\n  call i32 (ptr, ...) @printf(ptr @.mutual.fmt)\n"),
        else => unreachable,
    }
    try out.writeAll("  ret i32 0\n}\n");
}

fn printValue(stdout: *Io.Writer, cu: *const mutual.pipeline.CompileUnit, val: mutual.interp.Value) !void {
    switch (val) {
        .int => |n| {
            const it = cu.mainType().int_ty;
            const sh: u6 = @intCast(64 - it.bits);
            if (it.signed) try stdout.print("{d}\n", .{@as(i64, @bitCast(n << sh)) >> sh}) else try stdout.print("{d}\n", .{n});
        },
        .bool_val => |b| try stdout.print("{}\n", .{b}),
        .unit => try stdout.writeAll("()\n"),
        else => try stdout.print("{s}\n", .{@tagName(val)}),
    }
}
