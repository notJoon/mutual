pub const type_algebra = @import("type_algebra.zig");
pub const summary = @import("summary.zig");

pub const SubstEntry = type_algebra.SubstEntry;
pub const MonoTypeId = type_algebra.MonoTypeId;
pub const RhoTypeId = type_algebra.RhoTypeId;
pub const PolyTypeId = type_algebra.PolyTypeId;
pub const TypeVarId = type_algebra.TypeVarId;
pub const SkolemId = type_algebra.SkolemId;
pub const TypeDefId = type_algebra.TypeDefId;
pub const TraitDefId = type_algebra.TraitDefId;
pub const FnId = type_algebra.FnId;
pub const StaticId = type_algebra.StaticId;
pub const ClosureId = type_algebra.ClosureId;

pub const IntType = type_algebra.IntType;
pub const RefKind = type_algebra.RefKind;
pub const PassMode = type_algebra.PassMode;
pub const UsageGrade = type_algebra.UsageGrade;
pub const TypeProps = type_algebra.TypeProps;
pub const EffectSet = type_algebra.EffectSet;
pub const EffectMarkers = type_algebra.EffectMarkers;
pub const FnTraitKind = type_algebra.FnTraitKind;
pub const CallableKind = type_algebra.CallableKind;
pub const StructLayout = type_algebra.StructLayout;
pub const GenericParamDef = type_algebra.GenericParamDef;
pub const FieldDef = type_algebra.FieldDef;
pub const VariantDef = type_algebra.VariantDef;
pub const TypeDefKind = type_algebra.TypeDefKind;
pub const TypeDef = type_algebra.TypeDef;
pub const BuiltinTypeKind = type_algebra.BuiltinTypeKind;
pub const ClosureInfo = type_algebra.ClosureInfo;
pub const MonoType = type_algebra.MonoType;
pub const RhoType = type_algebra.RhoType;
pub const PolyType = type_algebra.PolyType;
pub const TypeArena = type_algebra.TypeArena;

pub const OriginSlot = summary.OriginSlot;
pub const FlowPair = summary.FlowPair;
pub const CallSlot = summary.CallSlot;
pub const InitTarget = summary.InitTarget;
pub const DeclaredBounds = summary.DeclaredBounds;
pub const FnSummary = summary.FnSummary;
pub const ApiCompatibility = summary.ApiCompatibility;
pub const checkApiLock = summary.checkApiLock;

test {
    @import("std").testing.refAllDecls(@This());
}
