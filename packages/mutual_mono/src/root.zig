pub const mono = @import("mono.zig");

pub const FieldLayout = mono.FieldLayout;
pub const TypeLayout = mono.TypeLayout;
pub const WitnessTable = mono.WitnessTable;
pub const MonoFn = mono.MonoFn;
pub const MonoModule = mono.MonoModule;
pub const computeSizeAlign = mono.computeSizeAlign;
pub const isFat = mono.isFat;
pub const fieldAt = mono.fieldAt;
pub const argOf = mono.argOf;
pub const monomorphize = mono.monomorphize;

test {
    @import("std").testing.refAllDecls(@This());
}
