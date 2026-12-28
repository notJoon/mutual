//! Integer literals retain their checked machine type through evaluation.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Integer {
    U8(u8),
    U16(u16),
    U32(u32),
    U64(u64),
    U128(u128),
    Usize(usize),
    I8(i8),
    I16(i16),
    I32(i32),
    I64(i64),
    I128(i128),
    Isize(isize),
}

impl Integer {
    pub(crate) fn parse(name: &str, digits: &str) -> Option<Self> {
        let digits = if digits.starts_with('-') && digits[1..].bytes().all(|b| b == b'0') {
            "0"
        } else {
            digits
        };
        Some(match name {
            "u8" => Self::U8(digits.parse().ok()?),
            "u16" => Self::U16(digits.parse().ok()?),
            "u32" => Self::U32(digits.parse().ok()?),
            "u64" => Self::U64(digits.parse().ok()?),
            "u128" => Self::U128(digits.parse().ok()?),
            "usize" => Self::Usize(digits.parse().ok()?),
            "i8" => Self::I8(digits.parse().ok()?),
            "i16" => Self::I16(digits.parse().ok()?),
            "i32" => Self::I32(digits.parse().ok()?),
            "i64" => Self::I64(digits.parse().ok()?),
            "i128" => Self::I128(digits.parse().ok()?),
            "isize" => Self::Isize(digits.parse().ok()?),
            _ => return None,
        })
    }
}
