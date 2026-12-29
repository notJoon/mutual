//! Mutual grammar and highlight captures for Tree-sitter.
mod highlight;
pub use highlight::Highlighter;

use tree_sitter_language::LanguageFn;

extern "C" {
    fn tree_sitter_mutual() -> *const ();
}

/// Generated Mutual parser, linked by the build script.
pub const LANGUAGE: LanguageFn = unsafe { LanguageFn::from_raw(tree_sitter_mutual) };

/// Highlight queries shared by the REPL and editors.
pub const HIGHLIGHTS: &str = include_str!("../../queries/highlights.scm");

#[cfg(test)]
mod tests {
    #[test]
    fn consecutive_statements_require_a_separator() {
        let mut parser = tree_sitter::Parser::new();
        parser.set_language(&super::LANGUAGE.into()).unwrap();
        for (first, second, separators) in [
            ("fn main() { print(1u8)", "print(2u8) }", [";", "\n"]),
            ("print(1u8)", "print(2u8)", [";", "\n"]),
            ("impl P { fn a() {}", "fn b() {} }", [";", "\n"]),
            ("match x { true -> 1u8", "false -> 2u8 }", [",", "\n"]),
        ] {
            for separator in [" ", separators[0], separators[1]] {
                let source = format!("{first}{separator}{second}");
                let tree = parser.parse(&source, None).unwrap();
                assert_eq!(tree.root_node().has_error(), separator == " ", "{source}");
            }
        }
    }
}
