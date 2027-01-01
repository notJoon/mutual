macro_rules! kinds {
    (
        nodes { $($kind:ident => $doc:literal),+ $(,)? }
        keywords { $($kw:ident => $word:literal),+ $(,)? }
        punctuation { $($punct:ident => $symbol:literal),+ $(,)? }
        glued { $($glue:ident => $pair:literal),+ $(,)? }
    ) => {
        #[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
        #[allow(non_camel_case_types)]
        #[repr(u16)]
        /// Identifies a token or a concrete syntax node.
        #[non_exhaustive]
        pub enum SyntaxKind {
            $(#[doc = $doc] $kind,)+
            $(#[doc = concat!("Matches the `", $word, "` keyword.")] $kw,)+
            $(#[doc = concat!("Matches the `", $symbol, "` punctuation token.")] $punct,)+
            $(#[doc = concat!("Matches the `", $pair, "` operator.")] $glue,)+
        }

        impl SyntaxKind {
            pub(crate) fn keyword(word: &str) -> Self {
                match word { $($word => Self::$kw,)+ _ => Self::IDENT }
            }

            pub(crate) fn punctuation(source: &str) -> Option<(Self, usize)> {
                const TABLE: &[(&str, SyntaxKind)] = &[$(($symbol, SyntaxKind::$punct)),+];
                // Comparing the first byte first skips almost every full prefix comparison.
                let first = *source.as_bytes().first()?;
                TABLE
                    .iter()
                    .find(|(text, _)| text.as_bytes()[0] == first && source.starts_with(text))
                    .map(|(text, kind)| (*kind, text.len()))
            }

            /// Returns the spelling of a keyword or punctuation token.
            pub fn spelling(self) -> Option<&'static str> {
                match self {
                    $(Self::$kw => Some($word),)+
                    $(Self::$punct => Some($symbol),)+
                    $(Self::$glue => Some($pair),)+
                    _ => None,
                }
            }
        }

        impl rowan::Language for MutualLang {
            type Kind = SyntaxKind;

            fn kind_from_raw(raw: rowan::SyntaxKind) -> SyntaxKind {
                const KINDS: &[SyntaxKind] = &[$(SyntaxKind::$kind,)+ $(SyntaxKind::$kw,)+ $(SyntaxKind::$punct,)+ $(SyntaxKind::$glue,)+];
                KINDS[usize::from(raw.0)]
            }

            fn kind_to_raw(kind: SyntaxKind) -> rowan::SyntaxKind {
                rowan::SyntaxKind(kind as u16)
            }
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
/// Associates Mutual syntax kinds with Rowan trees.
pub enum MutualLang {}

kinds! {
    nodes {
        WHITESPACE => "Represents whitespace.",
        NEWLINE => "Represents a line break.",
        COMMENT => "Represents comment.",
        IDENT => "Represents an identifier.",
        INTEGER => "Represents an integer literal.",
        STRING => "Represents a string literal.",
        ERROR => "Represents a token or node recovered after an error.",
        EOF => "Represents the end of the input.",
        REPL => "Pads a REPL input to its offset in the session source.",
        FILE => "Represents file.",
        PUB_ITEM => "Represents a public item.",
        IMPORT => "Represents import.",
        FN_DEF => "Represents a function declaration.",
        IMPL => "Represents an implementation.",
        TRAIT => "Represents a trait declaration.",
        RECORD => "Represents a struct literal or record pattern.",
        BASE => "Represents the `..base` that supplies the unlisted fields of a struct literal.",
        REST => "Represents the `..` that discards the unlisted fields of a record pattern.",
        STRUCT => "Represents a structure declaration.",
        ENUM => "Represents an enumeration declaration.",
        FOR_TYPE => "Represents the target of an implementation.",
        GENERICS => "Represents a generic parameter list.",
        PARAMS => "Represents a parameter list.",
        PARAM_GROUP => "Represents parameters that share a type.",
        RET => "Represents a return type annotation.",
        FROM => "Represents a source clause.",
        SLOT => "Represents an access slot.",
        USE => "Represents an access clause.",
        WHERE => "Represents a constraint clause.",
        CONSTRAINT => "Represents constraint.",
        ATOM => "Represents an atomic name or literal.",
        APPLY => "Represents a type application or constructor pattern.",
        GROUP => "Represents a parenthesized form.",
        UNIT => "Represents the unit value or type.",
        TUPLE => "Represents a tuple.",
        ARRAY_TYPE => "Represents array type.",
        FN_TYPE => "Represents a function type.",
        DYN_TYPE => "Represents a dynamic function type.",
        ARROW => "Represents a function arrow.",
        MODE => "Represents a mode qualifier.",
        FORALL => "Represents a universally quantified type.",
        BLOCK => "Represents block.",
        BIND => "Represents a pattern binding.",
        MUT_BIND => "Represents an initialized mutable binding.",
        MUT_DECL => "Represents a mutable variable declaration.",
        STORE => "Represents an assignment.",
        RETURN => "Represents a return statement.",
        BREAK => "Represents a break statement.",
        CONTINUE => "Represents a continue statement.",
        BINARY => "Represents a binary expression.",
        PREFIX => "Represents a prefix expression.",
        FIELD => "Represents a field access.",
        TRY => "Represents a postfix try expression.",
        INDEX => "Represents index.",
        CALL => "Represents call.",
        SPECIALIZE => "Represents explicit type arguments.",
        LAMBDA => "Represents lambda.",
        ANNOTATION => "Represents a type annotation.",
        ARRAY => "Represents array.",
        REPEAT => "Represents an array repetition.",
        LET => "Represents a pattern condition.",
        IF => "Represents if.",
        MATCH => "Represents match.",
        ARM => "Represents a match arm.",
        GUARD => "Represents a match guard.",
        FOR => "Represents for.",
        WHILE => "Represents while.",
        LOOP => "Represents loop.",
        UNSAFE => "Represents unsafe.",
    }
    keywords {
        IMPORT_KW => "import",
        PUB_KW => "pub",
        FN_KW => "fn",
        STRUCT_KW => "struct",
        ENUM_KW => "enum",
        IMPL_KW => "impl",
        FOR_KW => "for",
        TRAIT_KW => "trait",
        COPY_KW => "copy",
        LINEAR_KW => "linear",
        VIEW_KW => "view",
        SELF_KW => "self",
        MUT_KW => "mut",
        OUT_KW => "out",
        FROM_KW => "from",
        USE_KW => "use",
        WHERE_KW => "where",
        ONCE_KW => "once",
        DYN_KW => "dyn",
        RETURN_KW => "return",
        BREAK_KW => "break",
        CONTINUE_KW => "continue",
        TRUE_KW => "true",
        FALSE_KW => "false",
        IF_KW => "if",
        ELSE_KW => "else",
        MATCH_KW => "match",
        IN_KW => "in",
        WHILE_KW => "while",
        LOOP_KW => "loop",
        UNSAFE_KW => "unsafe",
        UNDERSCORE => "_",
    }
    punctuation {
        COLON_COLON => "::",
        COLON_EQ => ":=",
        THIN_ARROW => "->",
        DOT_DOT => "..",
        PLUS_PERCENT => "+%",
        MINUS_PERCENT => "-%",
        STAR_PERCENT => "*%",
        PLUS_PIPE => "+|",
        MINUS_PIPE => "-|",
        LT_EQ => "<=",
        GT_EQ => ">=",
        EQ_EQ => "==",
        BANG_EQ => "!=",
        PIPE_PIPE => "||",
        L_PAREN => "(",
        R_PAREN => ")",
        L_BRACK => "[",
        R_BRACK => "]",
        L_BRACE => "{",
        R_BRACE => "}",
        DOT => ".",
        COMMA => ",",
        COLON => ":",
        SEMI => ";",
        QUESTION => "?",
        EQ => "=",
        PLUS => "+",
        MINUS => "-",
        STAR => "*",
        SLASH => "/",
        PERCENT => "%",
        LT => "<",
        GT => ">",
        BANG => "!",
        AMP => "&",
        PIPE => "|",
        CARET => "^",
    }
    glued {
        AMP_AMP => "&&",
        LT_LT => "<<",
        GT_GT => ">>",
        PLUS_EQ => "+=",
        MINUS_EQ => "-=",
        STAR_EQ => "*=",
        SLASH_EQ => "/=",
        PERCENT_EQ => "%=",
        AMP_EQ => "&=",
        PIPE_EQ => "|=",
        CARET_EQ => "^=",
        LT_LT_EQ => "<<=",
        GT_GT_EQ => ">>=",
    }
}

impl SyntaxKind {
    /// Returns whether the parser skips this token between grammar elements.
    pub fn is_trivia(self) -> bool {
        matches!(self, Self::WHITESPACE | Self::NEWLINE | Self::COMMENT)
    }
}

/// A lossless Mutual syntax node.
pub type SyntaxNode = rowan::SyntaxNode<MutualLang>;
/// A leaf token in a Mutual syntax tree.
pub type SyntaxToken = rowan::SyntaxToken<MutualLang>;
/// A node or token in a Mutual syntax tree.
pub type SyntaxElement = rowan::SyntaxElement<MutualLang>;
