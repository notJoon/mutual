use crate::RuntimeKind::{self, DivisionByZero, InvalidShift, InvalidValue, Overflow};
use infer::{hir::BinOp, integer::Integer};

pub(crate) enum ResultValue {
    Number(Integer),
    Bool(bool),
}

pub(crate) fn negate(n: Integer) -> Result<Integer, RuntimeKind> {
    Integer::new(n.ty(), -n.value()).ok_or(Overflow)
}

pub(crate) fn binary(op: BinOp, left: Integer, right: Integer) -> Result<ResultValue, RuntimeKind> {
    use BinOp::*;
    let ty = left.ty();
    if ty != right.ty() {
        return Err(InvalidValue);
    }
    let (a, b) = (left.value(), right.value());
    let (min, max) = ty.bounds().into_inner();
    let value = match op {
        Add => a + b,
        Sub => a - b,
        Mul => a.checked_mul(b).ok_or(Overflow)?,
        WrappingAdd => ty.wrap(a + b),
        WrappingSub => ty.wrap(a - b),
        WrappingMul => ty.wrap(a.wrapping_mul(b)),
        SaturatingAdd => (a + b).clamp(min, max),
        SaturatingSub => (a - b).clamp(min, max),
        Div | Rem if b == 0 => return Err(DivisionByZero),
        Div | Rem if a == min && b == -1 => return Err(Overflow),
        Div => a / b,
        Rem => a % b,
        Shl | Shr if !(0..i128::from(ty.bits())).contains(&b) => return Err(InvalidShift),
        Shl => ty.wrap(a << b),
        Shr => a >> b,
        BitAnd => a & b,
        BitOr => a | b,
        BitXor => a ^ b,
        op if op.is_comparison() => return Ok(ResultValue::Bool(op.compare(a.cmp(&b)))),
        _ => return Err(InvalidValue),
    };
    Ok(ResultValue::Number(
        Integer::new(ty, value).ok_or(Overflow)?,
    ))
}
