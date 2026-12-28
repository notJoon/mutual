use crate::eval::RuntimeKind::{self, DivisionByZero, InvalidShift, Overflow};
use infer::integer::Integer::{self, *};
use std::fmt::{self, Display};

pub(crate) enum ResultValue {
    Number(Integer),
    Bool(bool),
}

// Each operation uses the native Rust type selected by the checker.
macro_rules! with_integer {
    ($number:expr, $body:ident) => {
        match $number {
            U8(v) => $body!(U8, v),
            U16(v) => $body!(U16, v),
            U32(v) => $body!(U32, v),
            U64(v) => $body!(U64, v),
            U128(v) => $body!(U128, v),
            Usize(v) => $body!(Usize, v),
            I8(v) => $body!(I8, v),
            I16(v) => $body!(I16, v),
            I32(v) => $body!(I32, v),
            I64(v) => $body!(I64, v),
            I128(v) => $body!(I128, v),
            Isize(v) => $body!(Isize, v),
        }
    };
}

pub(crate) struct Decimal(pub Integer);
impl Display for Decimal {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        macro_rules! decimal {
            ($kind:ident,$v:ident) => {
                $v.fmt(f)
            };
        }
        with_integer!(self.0, decimal)
    }
}

pub(crate) fn negate(n: Integer) -> Result<Integer, RuntimeKind> {
    macro_rules! neg {
        ($kind:ident,$v:ident) => {
            $v.checked_neg().map($kind).ok_or(Overflow)
        };
    }
    with_integer!(n, neg)
}

pub(crate) fn binary(op: &str, left: Integer, right: Integer) -> Result<ResultValue, RuntimeKind> {
    macro_rules! apply {
        ($kind:ident,$a:ident) => {{
            let $kind(b) = right else {
                return Err(RuntimeKind::InvalidValue);
            };
            let value = match op {
                "+" => $a.checked_add(b).ok_or(Overflow)?,
                "-" => $a.checked_sub(b).ok_or(Overflow)?,
                "*" => $a.checked_mul(b).ok_or(Overflow)?,
                "+%" => $a.wrapping_add(b),
                "-%" => $a.wrapping_sub(b),
                "*%" => $a.wrapping_mul(b),
                "+|" => $a.saturating_add(b),
                "-|" => $a.saturating_sub(b),
                "/" | "%" if b == 0 => return Err(DivisionByZero),
                "/" => $a.checked_div(b).ok_or(Overflow)?,
                "%" => $a.checked_rem(b).ok_or(Overflow)?,
                "<<" | ">>" => {
                    let shift = u32::try_from(b).map_err(|_| InvalidShift)?;
                    if op == "<<" {
                        $a.checked_shl(shift)
                    } else {
                        $a.checked_shr(shift)
                    }
                    .ok_or(InvalidShift)?
                }
                "&" => $a & b,
                "|" => $a | b,
                "^" => $a ^ b,
                "==" => return Ok(ResultValue::Bool($a == b)),
                "!=" => return Ok(ResultValue::Bool($a != b)),
                "<" => return Ok(ResultValue::Bool($a < b)),
                "<=" => return Ok(ResultValue::Bool($a <= b)),
                ">" => return Ok(ResultValue::Bool($a > b)),
                ">=" => return Ok(ResultValue::Bool($a >= b)),
                _ => return Err(RuntimeKind::InvalidValue),
            };
            Ok(ResultValue::Number($kind(value)))
        }};
    }
    with_integer!(left, apply)
}
