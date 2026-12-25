pub const ir = @import("ir.zig");
pub const lower = @import("lower.zig");
pub const printer = @import("printer.zig");

pub const BlockId = ir.BlockId;
pub const NirLocalId = ir.NirLocalId;
pub const OriginVarId = ir.OriginVarId;
pub const StmtPoint = ir.StmtPoint;
pub const PlaceRoot = ir.PlaceRoot;
pub const Projection = ir.Projection;
pub const Place = ir.Place;
pub const NirLocal = ir.NirLocal;
pub const ConstVal = ir.ConstVal;
pub const Operand = ir.Operand;
pub const BinOp = ir.BinOp;
pub const UnOp = ir.UnOp;
pub const BorrowKind = ir.BorrowKind;
pub const Rvalue = ir.Rvalue;
pub const CallCallee = ir.CallCallee;
pub const IntrinsicKind = ir.IntrinsicKind;
pub const StmtKind = ir.StmtKind;
pub const Stmt = ir.Stmt;
pub const TerminatorKind = ir.TerminatorKind;
pub const Terminator = ir.Terminator;
pub const BasicBlock = ir.BasicBlock;
pub const NirStatic = ir.NirStatic;
pub const ContextRootKind = ir.ContextRootKind;
pub const ContextRoot = ir.ContextRoot;
pub const NirFn = ir.NirFn;
pub const NirModule = ir.NirModule;

pub const lowerToNir = lower.lowerToNir;
pub const formatNirModule = printer.formatNirModule;

test {
    @import("std").testing.refAllDecls(@This());
}
