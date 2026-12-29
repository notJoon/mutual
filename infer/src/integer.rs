//! Machine integer types and values representable at each width.
macro_rules! integer_types {
    ($($variant:ident => $primitive:ident),+ $(,)?) => {
        /// Identifies a Mutual integer type.
        #[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
        pub enum IntTy {
            $(#[doc = concat!("Represents a `", stringify!($primitive), "` integer.")] $variant,)+
        }

        impl IntTy {
            /// Recognizes an integer type name or literal suffix.
            pub fn from_suffix(suffix: &str) -> Option<Self> {
                match suffix {
                    $(stringify!($primitive) => Some(Self::$variant),)+
                    _ => None,
                }
            }

            /// Returns the source spelling.
            pub fn name(self) -> &'static str {
                match self { $(Self::$variant => stringify!($primitive),)+ }
            }

            /// Returns the bit width on the current target.
            #[inline]
            pub fn bits(self) -> u32 {
                match self { $(Self::$variant => $primitive::BITS,)+ }
            }

            /// Reports whether negative values are representable.
            #[inline]
            pub fn signed(self) -> bool {
                match self { $(Self::$variant => $primitive::MIN != 0,)+ }
            }

            /// Returns the inclusive minimum and maximum as 64 bit words, with negative bounds extended by ones.
            #[inline]
            pub fn bounds_bits(self) -> (u64, u64) {
                match self { $(Self::$variant => ($primitive::MIN as u64, $primitive::MAX as u64),)+ }
            }

            /// Returns the inclusive bounds of this type.
            pub fn bounds(self) -> std::ops::RangeInclusive<i128> {
                let (min, max) = self.bounds_bits();
                i128::from(min as i64)..=i128::from(max)
            }

            /// Wraps `value` modulo two to the power of the bit width and interprets it at this type.
            pub fn wrap(self, value: i128) -> i128 {
                match self { $(Self::$variant => value as $primitive as i128,)+ }
            }
        }
    };
}

integer_types! {
    U8 => u8, U16 => u16, U32 => u32, U64 => u64, Usize => usize,
    I8 => i8, I16 => i16, I32 => i32, I64 => i64, Isize => isize,
}

/// A machine integer whose value fits its type.
/// Ordering compares the [`IntTy`] first and the mathematical value within each type.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Integer {
    ty: IntTy,
    bits: u64,
}

impl Integer {
    /// Constructs a value if it is representable.
    pub fn new(ty: IntTy, value: i128) -> Option<Self> {
        ty.bounds()
            .contains(&value)
            .then_some(Self::from_bits(ty, value as u64))
    }

    /// Interprets the low bits at the declared width.
    #[inline]
    pub fn from_bits(ty: IntTy, bits: u64) -> Self {
        // The stored word represents the entire value even when the declared type is narrower.
        let unused = 64 - ty.bits();
        let bits = if ty.signed() {
            (((bits << unused) as i64) >> unused) as u64
        } else {
            (bits << unused) >> unused
        };
        Self { ty, bits }
    }

    /// Returns the machine integer type.
    #[inline]
    pub fn ty(self) -> IntTy {
        self.ty
    }

    /// Returns the 64 bit representation, with ones in the upper bits for negative values.
    #[inline]
    pub fn bits(self) -> u64 {
        self.bits
    }

    /// Returns the mathematical value.
    #[inline]
    pub fn value(self) -> i128 {
        if self.ty.signed() {
            i128::from(self.bits as i64)
        } else {
            i128::from(self.bits)
        }
    }
}

impl Ord for Integer {
    fn cmp(&self, other: &Self) -> std::cmp::Ordering {
        self.ty.cmp(&other.ty).then_with(|| {
            if self.ty.signed() {
                (self.bits as i64).cmp(&(other.bits as i64))
            } else {
                self.bits.cmp(&other.bits)
            }
        })
    }
}

impl PartialOrd for Integer {
    fn partial_cmp(&self, other: &Self) -> Option<std::cmp::Ordering> {
        Some(self.cmp(other))
    }
}
