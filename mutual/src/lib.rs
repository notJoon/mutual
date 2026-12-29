//! Check and execute Mutual source programs.
mod arithmetic;
/// Evaluates checked Mutual modules.
pub mod eval;
mod lower;
pub use eval::{eval, RuntimeKind};
use infer::{
    hir::{ExprId, Module},
    integer::Integer,
};
use syntax::TextRange;

/// Classifies errors when translating syntax to the checked language.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LowerKind {
    /// The syntax has no executable representation.
    Unsupported,
    /// An integer literal has an unknown suffix.
    InvalidSuffix,
}

/// Classifies entry point validation errors.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EntryKind {
    /// The module has no main function.
    MissingMain,
    /// The main function has parameters.
    InvalidMain,
}

/// Identifies the stage and specific cause of a diagnostic.
#[derive(Debug, PartialEq, Eq)]
pub enum DiagnosticKind {
    /// Reports a parser error.
    Syntax(syntax::ErrorKind),
    /// Reports a type checking error.
    Type(infer::ErrorKind),
    /// Reports a lowering error.
    Lower(LowerKind),
    /// Reports an invalid entry point.
    Entry(EntryKind),
    /// Reports an execution error.
    Runtime(RuntimeKind),
}

/// Describes a source error and any associated guidance.
#[derive(Debug)]
pub struct Diagnostic {
    /// Identifies the cause.
    pub kind: DiagnosticKind,
    /// Locates the primary error in bytes.
    pub span: Option<TextRange>,
    /// Locates and describes a related source range.
    pub related: Option<(TextRange, &'static str)>,
    /// Suggests a correction when available.
    pub help: Option<&'static str>,
    /// Describes the error for the user.
    pub message: String,
}

impl Diagnostic {
    /// Creates a diagnostic without a related range or help.
    pub fn new(
        kind: DiagnosticKind,
        span: impl Into<Option<TextRange>>,
        message: impl Into<String>,
    ) -> Self {
        Self {
            kind,
            span: span.into(),
            related: None,
            help: None,
            message: message.into(),
        }
    }
}

impl From<infer::Diagnostic> for Diagnostic {
    fn from(e: infer::Diagnostic) -> Self {
        Self {
            kind: DiagnosticKind::Type(e.kind),
            span: Some(e.span),
            related: e.related,
            help: e.help,
            message: e.message,
        }
    }
}

/// Holds a checked module and its inferred types.
#[derive(Debug)]
pub struct Program {
    module: Module,
    types: infer::Checked,
}

impl Program {
    /// Returns the checked expressions and their module-local identifiers.
    pub fn module(&self) -> &Module {
        &self.module
    }

    /// Returns the resolved type of an expression, when determined.
    pub fn type_at(&self, id: ExprId) -> Option<&infer::InferredType> {
        self.types.type_at(id)
    }

    /// Returns the range-checked value of an integer literal.
    pub fn literal(&self, id: ExprId) -> Option<Integer> {
        self.types.literal(id)
    }

    /// Returns the resolved method function index.
    pub fn target(&self, id: ExprId) -> Option<usize> {
        self.types.target(id)
    }

    /// Returns the resolved field indices for a read or store.
    pub fn path(&self, id: ExprId) -> &[usize] {
        self.types.path(id)
    }

    /// Returns the inferred signature of a named function.
    pub fn signature(&self, name: &str) -> Option<&str> {
        self.types.signature(name)
    }
}

/// Parses and type-checks a source file.
pub fn check(src: &str) -> Result<Program, Vec<Diagnostic>> {
    let tree = syntax::parse_file(src).into_result().map_err(|errors| {
        errors
            .into_iter()
            .map(|e| Diagnostic {
                span: Some(e.span),
                message: e.to_string(),
                related: e.related.zip(e.related_label()),
                help: e.help(),
                kind: DiagnosticKind::Syntax(e.kind),
            })
            .collect::<Vec<_>>()
    })?;
    check_tree(&tree)
}

/// Checks a successfully parsed file.
fn check_tree(root: &syntax::SyntaxNode) -> Result<Program, Vec<Diagnostic>> {
    let module = lower::lower(root)?;
    let types = infer::check_module(&module)
        .map_err(|errors| errors.into_iter().map(Diagnostic::from).collect::<Vec<_>>())?;
    Ok(Program { module, types })
}
