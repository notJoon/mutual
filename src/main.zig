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
            \\  mutualc emit-llvm <file.mt>  Emit LLVM IR (.ll)
            \\  mutualc run <file.mt>        Check & execute main() via NIR dynamic-aliasing interpreter
            \\
        , .{});
        try stdout.flush();
        return;
    }

    const cmd = args[1];
    const path = args[2];
    if (args.len != 3 and !(args.len == 5 and std.mem.eql(u8, args[3], "--api-lock"))) return error.InvalidArguments;
    const source = try Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(16 * 1024 * 1024));
    defer gpa.free(source);

    var cu = try mutual.CompileUnit.init(gpa);
    defer cu.deinit(gpa);

    try cu.compileAll(gpa, path, source, null);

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
    } else if (std.mem.eql(u8, cmd, "run")) {
        const val = try cu.runMainInterp(gpa, 1_000_000);
        switch (val) {
            .int => |n| try stdout.print("{d}\n", .{n}),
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
