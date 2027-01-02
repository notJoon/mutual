//! Check and execute Mutual source programs.
//!
//! Choose an entry point to match how source arrives:
//! - [`check`] and [`eval()`] verify and run a complete module with a zero-argument `main`.
//! - [`eval_submission`] runs one block of statements against fixed declarations.
//! - [`ReplSession`] checks and executes successive declarations and statement blocks, carrying
//!   top-level bindings, values, and move or linear-consumption obligations across submissions.
//!
//! Static verification runs in three stages before any code executes: lossless parsing
//! ([`DiagnosticKind::Syntax`]), lowering and bidirectional rank-N type and grade inference
//! ([`DiagnosticKind::Lower`], [`DiagnosticKind::Type`]), and CFG dataflow for definite
//! initialization, affine moves, linear consumption, closure captures, view lifetimes, borrow conflicts, and match guards
//! ([`DiagnosticKind::Ownership`]). Keeping ownership in its own stage preserves pure type
//! verdicts for type-only callers while letting bytecode compilation reuse the verified CFG.
//!
//! ```
//! use mutual::{check, eval};
//!
//! let src = "
//!     linear struct Ticket { id: u32 }
//!     fn redeem(t: Ticket) -> u32 { Ticket { id } = t; id }
//!     fn main() { print(redeem(Ticket { id: 7 })) }
//! ";
//! let program = check(src).unwrap();
//! let mut out = Vec::new();
//! eval(&program, &mut out).unwrap();
//! assert_eq!(out, b"7\n");
//! ```
mod arithmetic;
mod borrow;
mod cfg;
/// Evaluates checked Mutual modules.
pub mod eval;
/// Formats Mutual source files in Rust style.
pub mod fmt;
mod lower;
mod ownership;
mod summary;
pub use eval::{eval, RuntimeKind};
pub use fmt::format;
use infer::{
    hir::{strip_annotations, ExprId, Module},
    integer::Integer,
};
use std::borrow::Cow;
use syntax::{SyntaxNode, TextRange, TextSize};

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
    /// A return would exit the REPL submission itself.
    ReturnOutsideLambda,
}

/// Identifies the stage and specific cause of a diagnostic.
#[derive(Debug, PartialEq, Eq)]
pub enum DiagnosticKind {
    /// Reports a parser error.
    Syntax(syntax::ErrorKind),
    /// Reports a type checking error.
    Type(infer::ErrorKind),
    /// Reports an invalid move, uninitialized read, linear drop, invalid capture, borrow
    /// conflict, escaping view, or forbidden operation in a match guard.
    Ownership,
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
    /// Locates and describes related source ranges in display order.
    pub notes: Vec<(TextRange, String)>,
    /// Suggests a correction when available.
    pub help: Option<Box<str>>,
    /// Describes the error for the user.
    pub message: String,
}

impl Diagnostic {
    /// Creates a diagnostic without notes or help.
    pub fn new(
        kind: DiagnosticKind,
        span: impl Into<Option<TextRange>>,
        message: impl Into<String>,
    ) -> Self {
        Self {
            kind,
            span: span.into(),
            notes: Vec::new(),
            help: None,
            message: message.into(),
        }
    }

    /// Adds a note unless it would repeat the primary location or an earlier note.
    pub(crate) fn note(mut self, span: TextRange, label: impl Into<String>) -> Self {
        if self.span != Some(span) && self.notes.iter().all(|(at, _)| *at != span) {
            self.notes.push((span, label.into()));
        }
        self
    }

    pub(crate) fn help(mut self, help: impl Into<String>) -> Self {
        self.help = Some(help.into().into_boxed_str());
        self
    }
}

impl From<infer::Diagnostic> for Diagnostic {
    fn from(e: infer::Diagnostic) -> Self {
        Self {
            kind: if matches!(
                e.kind,
                infer::ErrorKind::NonCopyCapture | infer::ErrorKind::SharedReborrow
            ) {
                DiagnosticKind::Ownership
            } else {
                DiagnosticKind::Type(e.kind)
            },
            span: Some(e.span),
            notes: e.related.map(|(s, l)| (s, l.into())).into_iter().collect(),
            help: e.help,
            message: e.message,
        }
    }
}

impl From<syntax::Error> for Diagnostic {
    fn from(e: syntax::Error) -> Self {
        Self {
            span: Some(e.span),
            message: e.to_string(),
            notes: e
                .related
                .zip(e.related_label())
                .map(|(s, l)| (s, l.into()))
                .into_iter()
                .collect(),
            help: e.help().map(Into::into),
            kind: DiagnosticKind::Syntax(e.kind),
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

    /// Returns the resolved function index.
    pub fn target(&self, id: ExprId) -> Option<usize> {
        self.types.target(id)
    }

    /// Returns the field index selected by this projection.
    ///
    /// # Panics
    ///
    /// Panics unless `id` identifies a checked field projection.
    pub fn field_index(&self, id: ExprId) -> usize {
        self.types.field_index(id)
    }

    /// Returns the inferred signature of a named function.
    pub fn signature(&self, name: &str) -> Option<&str> {
        self.types.signature(name)
    }
}

/// Returns a checked program without executing the source file.
///
/// # Errors
///
/// Returns syntax, lowering or type diagnostics if the source cannot be checked.
/// [`DiagnosticKind::Ownership`] reports invalid moves, reads before initialization,
/// implicit linear drops, invalid captures, borrow conflicts, escaping views, and forbidden
/// operations in match guards.
pub fn check(src: &str) -> Result<Program, Vec<Diagnostic>> {
    let tree = parse_tree(src)?;
    check_module(lower::lower(&tree)?)
}

fn parse_tree(src: &str) -> Result<syntax::SyntaxNode, Vec<Diagnostic>> {
    syntax::parse_file(src)
        .into_result()
        .map_err(|errors| errors.into_iter().map(Diagnostic::from).collect())
}

fn check_module(mut module: Module) -> Result<Program, Vec<Diagnostic>> {
    let types = infer::check_module(&module).map_err(type_errors)?;
    strip_and_check_ownership(&mut module, &types, &mut Default::default())?;
    Ok(Program { module, types })
}

fn strip_and_check_ownership(
    m: &mut Module,
    t: &infer::Checked,
    summaries: &mut summary::Summaries,
) -> Result<(), Vec<Diagnostic>> {
    for f in &mut m.functions {
        strip_annotations(&mut f.body);
    }
    summary::check(t, &m.functions, summaries).map_err(|e| vec![e])
}

/// A rejected submission and the source its diagnostics refer to.
#[derive(Debug)]
pub struct Rejected {
    /// The accepted session source with the rejected input appended.
    pub source: String,
    /// Errors whose byte ranges index `source`.
    pub diagnostics: Vec<Diagnostic>,
}

/// Evaluates `statements` in the supplied `declarations` and writes output to `out`.
/// Returns whether the final value was echoed. An explicit `print` can write output
/// even when this returns `Ok(false)` or a later statement fails.
///
/// The declarations are checked before the statements are parsed, so when both contain
/// errors only the declaration errors are reported. Declarations in `statements` are syntax
/// errors. For more than one submission, use [`ReplSession`].
///
/// On error, match [`Diagnostic::kind`] and index the returned source with the
/// diagnostic's UTF-8 byte ranges. The source contains the declarations followed
/// by the statements, separated by a newline if needed.
///
/// ```
/// use mutual::{eval_submission, DiagnosticKind, RuntimeKind};
///
/// let rejected = eval_submission("", "255u8 + 1", &mut Vec::new()).unwrap_err();
/// let error = &rejected.diagnostics[0];
/// assert_eq!(error.kind, DiagnosticKind::Runtime(RuntimeKind::Overflow));
/// assert_eq!(&rejected.source[error.span.unwrap()], "255u8 + 1");
/// ```
pub fn eval_submission(
    declarations: &str,
    statements: &str,
    out: &mut dyn std::io::Write,
) -> Result<bool, Rejected> {
    let mut session = ReplSession::default();
    let mut echo = false;
    for (input, parse) in [
        (
            declarations,
            syntax::parse_file as fn(&str) -> syntax::ParseOutput,
        ),
        (statements, syntax::parse_statements),
    ] {
        if input.is_empty() {
            continue;
        }
        let tree = parse(input)
            .into_result()
            .map_err(|errors| session.reject(input, errors))?;
        echo = session.submit(tree, out)?;
    }
    Ok(echo)
}

/// The accepted declarations and statements of an interactive session, in submission order.
///
/// Each declaration group is lowered and type checked once, when it is submitted. Each
/// statement block is checked against the bindings that existed when it was submitted, so a
/// later declaration never changes the meaning of earlier code. Only the new statements
/// run, and their top-level bindings, values, and ownership state carry over to the next
/// submission: moved bindings stay unavailable until reassigned, and live linear bindings
/// remain in scope until consumed and cannot be shadowed while unconsumed.
///
/// A successful [`submit`](Self::submit) updates the session in place. A failed submission
/// leaves the session unchanged.
///
/// A session is single threaded. It shares values and compiled code through `Rc`, so it is
/// neither `Send` nor `Sync`.
///
/// ```
/// use mutual::ReplSession;
///
/// let parse = |src| syntax::parse_submission(src).into_result().unwrap();
/// let mut session = ReplSession::default();
/// session
///     .submit(parse("fn double(x: i64) -> i64 { x * 2 }"), &mut Vec::new())
///     .unwrap();
/// let mut first = Vec::new();
/// session.submit(parse("print(1i64); 7i64"), &mut first).unwrap();
/// assert_eq!(first, b"1\n7\n");
///
/// let mut out = Vec::new();
/// let echoed = session.submit(parse("double(21i64)"), &mut out).unwrap();
/// assert!(echoed);
/// assert_eq!(out, b"42\n");
/// ```
#[derive(Clone, Default)]
pub struct ReplSession {
    lower: lower::Cx,
    infer: infer::Session,
    vm: eval::Vm,
    // Summaries of every accepted function, indexed like the compiled functions.
    summaries: summary::Summaries,
    source: String,
}

impl ReplSession {
    /// Returns where `input` would be placed in the session source if it were submitted next.
    ///
    /// Diagnostic spans returned by [`submit`](Self::submit) are offsets into the session
    /// source. A span inside this range belongs to `input`, so subtracting the range start
    /// converts it to an offset into `input`.
    pub fn next_range(&self, input: &str) -> TextRange {
        let separator = !self.source.is_empty() && !self.source.ends_with('\n');
        TextRange::at(
            TextSize::of(self.source.as_str()) + TextSize::from(u32::from(separator)),
            TextSize::of(input),
        )
    }

    /// Returns the session source with `input` appended and its syntax errors in that source.
    fn reject(&self, input: &str, errors: Vec<syntax::Error>) -> Rejected {
        let mut source = self.source.clone();
        let offset = push_input(&mut source, input);
        let diagnostics = errors
            .into_iter()
            .map(|mut e| {
                e.span += offset;
                e.related = e.related.map(|s| s + offset);
                Diagnostic::from(e)
            })
            .collect();
        Rejected {
            source,
            diagnostics,
        }
    }

    fn execute(
        &mut self,
        tree: SyntaxNode,
        out: &mut dyn std::io::Write,
    ) -> Result<bool, Vec<Diagnostic>> {
        if tree.kind() == syntax::SyntaxKind::FILE {
            let mut module = self.lower.declarations(&tree)?;
            let mut infer = self.infer.clone();
            infer.declarations(&module).map_err(type_errors)?;
            strip_and_check_ownership(&mut module, infer.checked(), &mut self.summaries)?;
            self.vm.compile(&module.functions, infer.checked());
            debug_assert_eq!(self.summaries.len(), self.vm.function_count());
            self.infer = infer;
            return Ok(false);
        }
        // A session that starts with statements declares the prelude first.
        let mut declared = Cow::Borrowed(&self.infer);
        if let Some(prelude) = self.lower.prelude() {
            let module = Module {
                functions: Vec::new(),
                data: vec![prelude],
            };
            declared
                .to_mut()
                .declarations(&module)
                .map_err(type_errors)?;
        }
        let mut body = self.lower.statements(&tree).map_err(|e| vec![e])?;
        let infer = declared.with_statements(&body).map_err(type_errors)?;
        strip_annotations(&mut body);
        let echo = self
            .vm
            .statements(&body, infer.checked(), &self.summaries, out)
            .map_err(|e| vec![e])?;
        self.infer = infer;
        Ok(echo)
    }

    /// Checks and executes one input against this session.
    ///
    /// `tree` must be an error-free parse of one input, such as the root returned by
    /// [`syntax::parse_submission`] or [`syntax::parse_file`]. A `FILE` root is a declaration
    /// group. Any other root is lowered as a statement block, and a root that is not a
    /// `BLOCK` is rejected as unsupported.
    ///
    /// On success, updates the session and returns whether the final expression was echoed.
    /// Declarations never run code, so the flag is `false` for them.
    ///
    /// # Errors
    ///
    /// Returns the session source with the input appended and the diagnostics, whose spans
    /// index that source. Errors can come from lowering, type checking, ownership checking
    /// ([`DiagnosticKind::Ownership`]), entry validation or execution. A rejected input
    /// leaves the session values and their ownership state as they were before submission.
    ///
    /// # Output
    ///
    /// Only output from this input is written to `out`, including any final echo.
    /// Output written before a runtime error stays written.
    pub fn submit(
        &mut self,
        tree: SyntaxNode,
        out: &mut dyn std::io::Write,
    ) -> Result<bool, Rejected> {
        let lower = self.lower.clone();
        let len = self.source.len();
        let offset = push_input(&mut self.source, &tree.text().to_string());
        self.execute(syntax::rebase(tree, offset), out)
            .map_err(|diagnostics| {
                self.lower = lower;
                let source = self.source.clone();
                self.source.truncate(len);
                Rejected {
                    source,
                    diagnostics,
                }
            })
    }
}

/// Appends `input` on its own line and returns its offset.
fn push_input(source: &mut String, input: &str) -> TextSize {
    if !source.is_empty() && !source.ends_with('\n') {
        source.push('\n');
    }
    let offset = TextSize::of(source.as_str());
    source.push_str(input);
    offset
}

fn type_errors(errors: Vec<infer::Diagnostic>) -> Vec<Diagnostic> {
    errors.into_iter().map(Diagnostic::from).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn repl_discards_shapes_from_a_rejected_declaration() {
        let parse = |src| syntax::parse_file(src).into_result().unwrap();
        let mut session = ReplSession::default();
        let mut out = Vec::new();
        let rejected = session
            .submit(parse("struct P { x: Missing }"), &mut out)
            .unwrap_err();
        assert_eq!(
            rejected.diagnostics[0].kind,
            DiagnosticKind::Type(infer::ErrorKind::UnknownType)
        );
        assert_eq!(session.next_range("struct P {}").start(), TextSize::from(0));
        session.submit(parse("struct P {}"), &mut out).unwrap();
    }

    #[test]
    fn inference_session_keeps_only_accepted_inputs() {
        let mut lower = lower::Cx::default();
        let mut session = infer::Session::default();
        let mut declarations = |src| {
            lower
                .declarations(&syntax::parse_file(src).into_result().unwrap())
                .unwrap()
        };
        assert!(session
            .declarations(&declarations("fn f() -> bool { missing }"))
            .is_err());
        session
            .declarations(&declarations("fn f() -> bool { true }"))
            .unwrap();

        let mut statements = |src| {
            lower
                .statements(&syntax::parse_submission(src).into_result().unwrap())
                .unwrap()
        };
        session = session.with_statements(&statements("x = f()")).unwrap();
        assert!(session
            .with_statements(&statements("y = x; missing"))
            .is_err());
        assert!(session.with_statements(&statements("y")).is_err());
        session.with_statements(&statements("x")).unwrap();
    }
}
