macro_rules! kinds {
    ($($kind:ident),+ $(,)?) => {
        #[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
        #[allow(non_camel_case_types)]
        #[repr(u16)]
        pub enum SyntaxKind { $($kind),+ }

        impl rowan::Language for MutualLang {
            type Kind = SyntaxKind;

            fn kind_from_raw(raw: rowan::SyntaxKind) -> SyntaxKind {
                const KINDS: &[SyntaxKind] = &[$(SyntaxKind::$kind),+];
                KINDS[usize::from(raw.0)]
            }

            fn kind_to_raw(kind: SyntaxKind) -> rowan::SyntaxKind {
                rowan::SyntaxKind(kind as u16)
            }
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum MutualLang {}

kinds! {
    WHITESPACE, NEWLINE, COMMENT, IDENT, KEYWORD, INTEGER, STRING, PUNCT, ERROR, EOF,
    FILE, PUB_ITEM, IMPORT, FN_DEF, IMPL, TRAIT, STRUCT, ENUM, FOR_TYPE, GENERICS,
    PARAMS, PARAM_GROUP, RET, FROM, SLOT, USE, WHERE, CONSTRAINT,
    ATOM, APPLY, GROUP, UNIT, TUPLE, ARRAY_TYPE, FN_TYPE, DYN_TYPE, ARROW, MODE, FORALL,
    BLOCK, BIND, MUT_BIND, MUT_DECL, STORE, RETURN, BREAK, CONTINUE,
    BINARY, PREFIX, FIELD, TRY, INDEX, CALL, SPECIALIZE, LAMBDA,
    ANNOTATION, ARRAY, REPEAT, IF, MATCH, ARM, GUARD, FOR, WHILE, LOOP, UNSAFE,
}

impl SyntaxKind {
    pub fn trivia(self) -> bool {
        matches!(self, Self::WHITESPACE | Self::NEWLINE | Self::COMMENT)
    }
}

pub type SyntaxNode = rowan::SyntaxNode<MutualLang>;
pub type SyntaxToken = rowan::SyntaxToken<MutualLang>;
pub type SyntaxElement = rowan::SyntaxElement<MutualLang>;
