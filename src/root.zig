pub const pipeline = @import("pipeline.zig");

pub const base = pipeline.base;
pub const types = pipeline.types;
pub const syntax = pipeline.syntax;
pub const resolve = pipeline.resolve;
pub const sema = pipeline.sema;
pub const nir = pipeline.nir;
pub const check = pipeline.check;
pub const interp = pipeline.interp;
pub const mono = pipeline.mono;
pub const codegen = pipeline.codegen;
pub const link = pipeline.link;
pub const CompileUnit = pipeline.CompileUnit;

test {
    _ = @import("e2e_tests.zig");
}
