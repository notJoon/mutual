//! Formats Mutual source files in Rust (`rustfmt`) style.

mod doc;
mod format;

pub use doc::Config;

use crate::Diagnostic;
use syntax::SyntaxNode;

/// Formats a Mutual source file using default Rust-style settings (4-space indent, 100-column
/// target width).
///
/// # Errors
///
/// Returns syntax diagnostics without modifying the input if parsing fails.
pub fn format(src: &str) -> Result<String, Vec<Diagnostic>> {
    format_with(src, &Config::default())
}

/// Formats a Mutual source file with a custom [`Config`].
///
/// # Errors
///
/// Returns syntax diagnostics without modifying the input if parsing fails.
pub fn format_with(src: &str, config: &Config) -> Result<String, Vec<Diagnostic>> {
    let tree = syntax::parse_file(src)
        .into_result()
        .map_err(|errors| errors.into_iter().map(Diagnostic::from).collect::<Vec<_>>())?;
    Ok(format_node(&tree, config))
}

/// Formats an already-parsed, error-free Mutual syntax root.
pub fn format_node(root: &SyntaxNode, config: &Config) -> String {
    let doc = format::format_file(root);
    doc::render(&doc, config)
}
