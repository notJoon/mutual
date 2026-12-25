pub const unify = @import("unify.zig");
pub const typed_ir = @import("typed_ir.zig");
pub const checker = @import("checker.zig");

pub const Unifier = unify.Unifier;
pub const UnifyError = unify.UnifyError;
pub const TypedFnInfo = typed_ir.TypedFnInfo;
pub const TypedStaticInfo = typed_ir.TypedStaticInfo;
pub const TraitImplInfo = typed_ir.TraitImplInfo;
pub const CaptureEntry = typed_ir.CaptureEntry;
pub const TypedModule = typed_ir.TypedModule;
pub const typecheckModule = checker.typecheckModule;

test {
    @import("std").testing.refAllDecls(@This());
}
