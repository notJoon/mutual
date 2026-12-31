use crate::RuntimeKind::{self, DivisionByZero, InvalidShift, Overflow};
use infer::{hir::ArithOp, integer::Integer};

pub(crate) fn negate(n: Integer) -> Result<Integer, RuntimeKind> {
    binary(ArithOp::Sub, Integer::from_bits(n.ty(), 0), n)
}

#[inline(always)]
pub(crate) fn binary(op: ArithOp, left: Integer, right: Integer) -> Result<Integer, RuntimeKind> {
    use ArithOp::*;
    let ty = left.ty();
    debug_assert_eq!(ty, right.ty());
    let (min, max) = ty.bounds_bits();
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

/// Describes a failed binary operation with its operands, such as `255 + 1` overflowing `u8`.
#[cold]
pub(crate) fn describe(kind: RuntimeKind, op: ArithOp, left: Integer, right: Integer) -> String {
    let (a, b, ty) = (left.value(), right.value(), left.ty().name());
    let symbol = match op {
        ArithOp::Add => "+",
        ArithOp::Sub => "-",
        ArithOp::Mul => "*",
        ArithOp::Div => "/",
        ArithOp::Rem => "%",
        ArithOp::Shl => "<<",
        ArithOp::Shr => ">>",
        _ => return kind.to_string(),
    };
    match kind {
        Overflow => format!("`{a} {symbol} {b}` overflows `{ty}`"),
        DivisionByZero => format!("`{a} {symbol} {b}` divides by zero"),
        InvalidShift => format!(
            "shift amount `{b}` is outside `0..{}` for `{ty}`",
            left.ty().bits()
        ),
        _ => kind.to_string(),
    }
}

/// Describes a failed negation with its operand.
#[cold]
pub(crate) fn describe_negation(kind: RuntimeKind, n: Integer) -> String {
    if kind != Overflow {
        return kind.to_string();
    }
    format!("`-({})` overflows `{}`", n.value(), n.ty().name())
}
