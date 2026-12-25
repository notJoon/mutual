pub const linker = @import("linker.zig");

pub const RootSummary = linker.RootSummary;
pub const LinkedProgram = linker.LinkedProgram;
pub const checkContextRoots = linker.checkContextRoots;

test {
    @import("std").testing.refAllDecls(@This());
}
