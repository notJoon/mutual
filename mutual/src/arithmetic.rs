use crate::RuntimeKind::{self, DivisionByZero, InvalidShift, Overflow};
use infer::{hir::ArithOp, integer::Integer};

pub(crate) fn compare(left: Integer, right: Integer) -> std::cmp::Ordering {
    // Both operands share a type, so their extended bits order like their values.
    debug_assert_eq!(left.ty(), right.ty());
    if left.ty().signed() {
        (left.bits() as i64).cmp(&(right.bits() as i64))
    } else {
        left.bits().cmp(&right.bits())
    }
}

pub(crate) fn negate(n: Integer) -> Result<Integer, RuntimeKind> {
    binary(ArithOp::Sub, Integer::from_bits(n.ty(), 0), n)
}

#[inline(always)]
pub(crate) fn binary(op: ArithOp, left: Integer, right: Integer) -> Result<Integer, RuntimeKind> {
    use ArithOp::*;
    let ty = left.ty();
    debug_assert_eq!(ty, right.ty());
    // Derive the bounds from the width instead of materializing 128-bit ranges.
    let unused = 64 - ty.bits();
    let (min, max) = if ty.signed() {
        ((i64::MIN >> unused) as u64, (i64::MAX >> unused) as u64)
    } else {
        (0, u64::MAX >> unused)
    };
    macro_rules! calculate {
        ($native:ty) => {{
            let (a, b) = (left.bits() as $native, right.bits() as $native);
            let (min, max) = (min as $native, max as $native);
            let checked =
                |v: Option<$native>| v.filter(|n| (min..=max).contains(n)).ok_or(Overflow);
            match op {
                Add => checked(a.checked_add(b))?,
                Sub => checked(a.checked_sub(b))?,
                Mul => checked(a.checked_mul(b))?,
                WrappingAdd => a.wrapping_add(b),
                WrappingSub => a.wrapping_sub(b),
                WrappingMul => a.wrapping_mul(b),
                SaturatingAdd => a.saturating_add(b).clamp(min, max),
                SaturatingSub => a.saturating_sub(b).clamp(min, max),
                Div | Rem if b == 0 => return Err(DivisionByZero),
                Div | Rem if ty.signed() && a == min && b as i64 == -1 => return Err(Overflow),
                Div => a / b,
                Rem => a % b,
                Shl | Shr if b as u64 >= u64::from(ty.bits()) => return Err(InvalidShift),
                Shl => a << b,
                Shr => a >> b,
                BitAnd => a & b,
                BitOr => a | b,
                BitXor => a ^ b,
            }
        }};
    }
    let bits = if ty.signed() {
        calculate!(i64) as u64
    } else {
        calculate!(u64)
    };
    Ok(Integer::from_bits(ty, bits))
}
