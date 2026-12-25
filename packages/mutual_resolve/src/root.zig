pub const resolver = @import("resolver.zig");

pub const DefId = resolver.DefId;
pub const LocalId = resolver.LocalId;
pub const BuiltinKind = resolver.BuiltinKind;
pub const DefKind = resolver.DefKind;
pub const DefInfo = resolver.DefInfo;
pub const LocalInfo = resolver.LocalInfo;
pub const Res = resolver.Res;
pub const OriginTarget = resolver.OriginTarget;
pub const ResolvedModule = resolver.ResolvedModule;
pub const resolveModule = resolver.resolveModule;

test {
    @import("std").testing.refAllDecls(@This());
}
