//! Machine integer types and their range-checked values.
macro_rules! integer_types {
    ($($variant:ident => $primitive:ident),+ $(,)?) => {
        /// Identifies a Mutual integer type.
        #[derive(Debug, Clone, Copy, PartialEq, Eq)]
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

            /// Returns the inclusive bounds of this type.
            pub fn bounds(self) -> std::ops::RangeInclusive<i128> {
                match self { $(Self::$variant => $primitive::MIN as i128..=$primitive::MAX as i128,)+ }
            }

            /// Truncates a value to this type with two's-complement wrapping.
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
        // Shifting the value through the top of the word sign- or zero-extends it.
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

    /// Returns the zero- or sign-extended bits of the value.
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
