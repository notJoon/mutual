pub const interp = @import("interp.zig");

pub const InterpError = interp.InterpError;
pub const MemAddr = interp.MemAddr;
pub const Value = interp.Value;
pub const Interpreter = interp.Interpreter;

test {
    @import("std").testing.refAllDecls(@This());
}
