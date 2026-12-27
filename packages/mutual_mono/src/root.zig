pub const mono = @import("mono.zig");

pub const MonoFn = mono.MonoFn;
pub const MonoModule = mono.MonoModule;
pub const computeSizeAlign = mono.computeSizeAlign;
pub const isFat = mono.isFat;
pub const fieldAt = mono.fieldAt;
pub const ownsBox = mono.ownsBox;
pub const hasTypeParam = mono.hasTypeParam;
pub const isDynPtr = mono.isDynPtr;
pub const substArgs = mono.substArgs;
pub const monomorphize = mono.monomorphize;

test {
    @import("std").testing.refAllDecls(@This());
    _ = @import("layout_test.zig");
}
