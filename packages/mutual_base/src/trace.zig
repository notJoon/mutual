//! Opt-in debug trace for suspected soundness holes: `mutualc <cmd> <file.mt> --trace`.
//! Lines go to stderr as `trace[<tag>] <detail>`.
const std = @import("std");

pub var enabled: bool = false;

pub fn log(comptime tag: []const u8, comptime fmt: []const u8, args: anytype) void {
    if (enabled) std.debug.print("trace[" ++ tag ++ "] " ++ fmt ++ "\n", args);
}
