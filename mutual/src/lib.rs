mod arithmetic;
/// Evaluates checked Mutual modules.
pub mod eval;
pub use eval::eval;
mod lower;
pub use infer::{hir::Span, Diagnostic, Error as DiagnosticKind};
pub use lower::lower;

/// Holds a checked module and its inferred types.
#[derive(Debug)]
pub struct Checked {
    module: infer::hir::Module,
    types: infer::Checked,
}

impl Checked {
    /// Returns the inferred type at the given source range.
    pub fn type_at(&self, span: Span) -> Option<&infer::InferredType> {
        self.types.type_at(span)
    }

    /// Returns the inferred signature of a named function.
    pub fn signature(&self, name: &str) -> Option<&str> {
        self.types.signature(name)
    }
}

/// Parses and type-checks a source file.
pub fn check(src: &str) -> Result<Checked, Vec<Diagnostic>> {
    let tree = syntax::parse_file(src).into_result().map_err(|errors| {
        errors
            .into_iter()
            .map(|e| Diagnostic {
                kind: DiagnosticKind::Parse,
                span: lower::span(e.span),
                message: e.to_string(),
                related: e.related.map(lower::span).zip(e.related_label()),
                help: e.help(),
            })
            .collect::<Vec<_>>()
    })?;
    check_tree(&tree)
}

/// Checks a successfully parsed file.
pub fn check_tree(root: &syntax::SyntaxNode) -> Result<Checked, Vec<Diagnostic>> {
    let module = lower(root)?;
    let types = infer::check_module(&module)?;
    Ok(Checked { module, types })
}
