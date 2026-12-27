pub const type_algebra = @import("type_algebra.zig");
pub const summary = @import("summary.zig");

pub const SubstEntry = type_algebra.SubstEntry;
pub const MonoTypeId = type_algebra.MonoTypeId;
pub const TypeVarId = type_algebra.TypeVarId;
pub const TypeDefId = type_algebra.TypeDefId;
pub const FnId = type_algebra.FnId;
pub const StaticId = type_algebra.StaticId;
pub const ClosureId = type_algebra.ClosureId;

pub const IntType = type_algebra.IntType;
pub const RefKind = type_algebra.RefKind;
pub const PassMode = type_algebra.PassMode;
pub const UsageGrade = type_algebra.UsageGrade;
pub const TypeProps = type_algebra.TypeProps;
pub const FnTraitKind = type_algebra.FnTraitKind;
pub const CallableKind = type_algebra.CallableKind;
pub const StructLayout = type_algebra.StructLayout;
pub const TraitBound = type_algebra.TraitBound;
pub const GenericParamDef = type_algebra.GenericParamDef;
pub const CallableBound = type_algebra.CallableBound;
pub const FieldDef = type_algebra.FieldDef;
pub const VariantDef = type_algebra.VariantDef;
pub const TypeDefKind = type_algebra.TypeDefKind;
pub const TypeDef = type_algebra.TypeDef;
pub const BuiltinTypeKind = type_algebra.BuiltinTypeKind;
pub const ClosureInfo = type_algebra.ClosureInfo;
pub const CaptureMode = type_algebra.CaptureMode;
pub const MonoType = type_algebra.MonoType;
pub const TypeEnv = type_algebra.TypeEnv;
pub const TypeArena = type_algebra.TypeArena;

pub const OriginSlot = summary.OriginSlot;
pub const RetOrigin = summary.RetOrigin;
pub const FlowPair = summary.FlowPair;
pub const InitTarget = summary.InitTarget;
pub const DeclaredBounds = summary.DeclaredBounds;
pub const FnSummary = summary.FnSummary;

test {
    @import("std").testing.refAllDecls(@This());
}
