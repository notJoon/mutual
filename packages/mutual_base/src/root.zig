pub const span = @import("span.zig");
pub const interner = @import("interner.zig");
pub const diag = @import("diag.zig");
pub const bitset = @import("bitset.zig");
pub const csr = @import("csr.zig");
pub const graph = @import("graph.zig");
pub const trace = @import("trace.zig");

pub const FileId = span.FileId;
pub const Span = span.Span;
pub const LineCol = span.LineCol;
pub const SourceFile = span.SourceFile;
pub const SourceMap = span.SourceMap;

pub const SymbolId = interner.SymbolId;
pub const Interner = interner.Interner;

pub const Severity = diag.Severity;
pub const DiagCode = diag.DiagCode;
pub const Diagnostic = diag.Diagnostic;
pub const DiagnosticBag = diag.DiagnosticBag;

pub const BitSet = bitset.BitSet;
pub const DenseBitMatrix = bitset.DenseBitMatrix;
pub const Csr = csr.Csr;

pub const SccResult = graph.SccResult;
pub const RpoResult = graph.RpoResult;
pub const tarjanScc = graph.tarjanScc;
pub const computeRpo = graph.computeRpo;

test {
    @import("std").testing.refAllDecls(@This());
}
