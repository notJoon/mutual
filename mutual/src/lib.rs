mod arithmetic;
pub mod eval;
pub use eval::eval;
mod lower;
pub use infer::{hir::Span, Diagnostic, Error as DiagnosticKind};
pub use lower::lower;

#[derive(Debug)]
pub struct Checked {
    module: infer::hir::Module,
    types: infer::Checked,
}

impl Checked {
    pub fn type_at(&self, span: Span) -> Option<&infer::InferredType> {
        self.types.type_at(span)
    }
    pub fn signature(&self, name: &str) -> Option<&str> {
        self.types.signature(name)
    }
}

pub fn check(src: &str) -> Result<Checked, Vec<Diagnostic>> {
    let tree = syntax::parse_file(src).ok().map_err(|errors| {
        errors
            .into_iter()
            .map(|e| Diagnostic {
                kind: DiagnosticKind::Parse,
                span: Span {
                    start: e.span.start,
                    end: e.span.end,
                },
                message: e.to_string(),
            })
            .collect::<Vec<_>>()
    })?;
    let module = lower(&tree)?;
    let types = infer::check_module(&module)?;
    Ok(Checked { module, types })
}
