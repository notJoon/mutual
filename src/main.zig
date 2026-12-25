const std = @import("std");
const Io = std.Io;
const mutual = @import("mutual");
const nir = @import("mutual_nir");
const check = @import("mutual_check");

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const io = init.io;

    var stdout_buf: [4096]u8 = undefined;
    var stdout_fw: Io.File.Writer = .init(.stdout(), io, &stdout_buf);
    const stdout = &stdout_fw.interface;

    if (args.len < 3) {
        try stdout.print(
            \\mutualc v0.1 — Mutual Language Compiler
            \\Usage:
            \\  mutualc check <file.mt> [--api-lock prior.mti]   Run full 9-stage verification pipeline
            \\  mutualc emit-nir <file.mt>   Print RPO CSR NIR
            \\  mutualc emit-mti <file.mt>   Print .mti module interface summaries
            \\  mutualc emit-llvm <file.mt> [--standalone]  Emit LLVM IR (.ll), optionally with a printing native entry point
            \\  mutualc run <file.mt>        Check & execute main() via NIR dynamic-aliasing interpreter
            \\
        , .{});
        try stdout.flush();
        return;
    }

    const cmd = args[1];
    const path = args[2];
    const standalone = args.len == 4 and std.mem.eql(u8, cmd, "emit-llvm") and std.mem.eql(u8, args[3], "--standalone");
    if (args.len != 3 and !standalone and !(args.len == 5 and std.mem.eql(u8, args[3], "--api-lock"))) return error.InvalidArguments;
    const source = try Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(16 * 1024 * 1024));
    defer gpa.free(source);

    var cu = try mutual.CompileUnit.init(gpa);
    defer cu.deinit(gpa);

    const output: mutual.pipeline.Output = if (standalone) .standalone else if (std.mem.eql(u8, cmd, "emit-llvm") or std.mem.eql(u8, cmd, "check")) .llvm else if (std.mem.eql(u8, cmd, "run")) .interpreter else .analysis;
    try cu.compile(gpa, path, source, null, output);

    if (args.len == 5 and !cu.diags.hasErrors()) {
        const lock = try Io.Dir.cwd().readFileAlloc(io, args[4], gpa, .limited(16 * 1024 * 1024));
        defer gpa.free(lock);
        try check.checkInterfaceLock(gpa, &cu.checked.?, &cu.interner, lock, &cu.diags);
    }
    if (cu.diags.hasErrors()) {
        const rendered = try cu.diags.formatAll(gpa, &cu.source_map);
        defer gpa.free(rendered);
        try stdout.print("{s}", .{rendered});
        try stdout.flush();
        std.process.exit(1);
    }

    if (std.mem.eql(u8, cmd, "check")) {
        try stdout.print("OK: {s} passed all 9 stages ({d} functions checked)\n", .{
            path,
            cu.nir_mod.?.fns.items.len,
        });
    } else if (std.mem.eql(u8, cmd, "emit-nir")) {
        const txt = try nir.formatNirModule(gpa, &cu.nir_mod.?, &cu.interner);
        defer gpa.free(txt);
        try stdout.print("{s}", .{txt});
    } else if (std.mem.eql(u8, cmd, "emit-mti")) {
        const txt = try check.emitInterfaceFile(gpa, &cu.checked.?, &cu.interner);
        defer gpa.free(txt);
        try stdout.print("{s}", .{txt});
    } else if (std.mem.eql(u8, cmd, "emit-llvm")) {
        try stdout.print("{s}", .{cu.llvm_art.?.ir_text});
        if (standalone) try writeNativeEntry(stdout, cu.mainType());
    } else if (std.mem.eql(u8, cmd, "run")) {
        const val = cu.runMainInterp(gpa, 1_000_000) catch |err| {
            try stdout.print("{s}: interpreter error: {s}\n", .{ path, @errorName(err) });
            try stdout.flush();
            std.process.exit(1);
        };
        switch (val) {
            .int => |n| {
                const it = cu.mainType().int_ty;
                const shift: u6 = @intCast(64 - it.bits);
                if (it.signed) try stdout.print("{d}\n", .{@as(i64, @bitCast(n << shift)) >> shift}) else try stdout.print("{d}\n", .{n});
            },
            .bool_val => |b| try stdout.print("{}\n", .{b}),
            .unit => try stdout.print("()\n", .{}),
            else => try stdout.print("{s}\n", .{@tagName(val)}),
        }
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
