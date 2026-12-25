pub const llvm_backend = @import("llvm_backend.zig");

pub const LlvmArtifact = llvm_backend.LlvmArtifact;
pub const emitLlvmIr = llvm_backend.emitLlvmIr;
pub const llvmTypeStr = llvm_backend.llvmTypeStr;

test {
    @import("std").testing.refAllDecls(@This());
}
