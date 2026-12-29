//! Check and execute Mutual source programs.
mod arithmetic;
/// Evaluates checked Mutual modules.
pub mod eval;
mod lower;
pub use eval::{eval, RuntimeKind};
use infer::{
    hir::{ExprId, ExprKind, Function, Module, Stmt},
    integer::Integer,
};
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

impl From<syntax::Error> for Diagnostic {
    fn from(e: syntax::Error) -> Self {
        Self {
            span: Some(e.span),
            message: e.to_string(),
            related: e.related.zip(e.related_label()),
            help: e.help(),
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
    let tree = parse_tree(src)?;
    check_module(lower::lower(&tree)?)
}

fn parse_tree(src: &str) -> Result<syntax::SyntaxNode, Vec<Diagnostic>> {
    syntax::parse_file(src)
        .into_result()
        .map_err(|errors| errors.into_iter().map(Diagnostic::from).collect())
}

fn check_module(module: Module) -> Result<Program, Vec<Diagnostic>> {
    let types = infer::check_module(&module).map_err(type_errors)?;
    Ok(Program { module, types })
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
        (session, echo) = session.submit(tree, out)?;
    }
    Ok(echo)
}

const REPL_ENTRY: &str = "<repl>";

/// The accepted declarations and statements of an interactive session, in submission order.
///
/// Each declaration group is lowered and type checked once, when it is submitted. Each
/// statement block is checked against the bindings that existed when it was submitted, so a
/// later declaration never changes the meaning of earlier code. Statements are not kept as
/// live VM state: every statement submission replays all accepted statements.
///
/// A session is immutable. [`submit`](Self::submit) returns a new session and leaves the
/// receiver unchanged, so a failed submission needs no rollback.
///
/// ```
/// use mutual::ReplSession;
///
/// let parse = |src| syntax::parse_submission(src).into_result().unwrap();
/// let session = ReplSession::default();
/// let (session, _) = session
///     .submit(parse("fn double(x: i64) -> i64 { x * 2 }"), &mut Vec::new())
///     .unwrap();
/// let mut first = Vec::new();
/// let (session, _) = session.submit(parse("print(1i64); 7i64"), &mut first).unwrap();
/// assert_eq!(first, b"1\n7\n");
///
/// let mut out = Vec::new();
/// let (_, echoed) = session.submit(parse("double(21i64)"), &mut out).unwrap();
/// assert!(echoed);
/// assert_eq!(out, b"42\n");
/// ```
#[derive(Clone, Default)]
pub struct ReplSession {
    lower: lower::Cx,
    infer: infer::Session,
    functions: Vec<Function>,
    entry: Option<Function>,
    source: String,
    replay_bytes: usize,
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

    fn append(&mut self, input: &str, tree: SyntaxNode) -> Result<(), Rejected> {
        let offset = push_input(&mut self.source, input);
        self.check_input(syntax::rebase(tree, offset))
            .map_err(|diagnostics| Rejected {
                source: self.source.clone(),
                diagnostics,
            })
    }

    fn check_input(&mut self, tree: SyntaxNode) -> Result<(), Vec<Diagnostic>> {
        if tree.kind() == syntax::SyntaxKind::FILE {
            let module = self.lower.declarations(&tree)?;
            self.infer.declarations(&module).map_err(type_errors)?;
            self.functions.extend(module.functions);
            return Ok(());
        }
        let body = self.lower.statements(&tree).map_err(|e| vec![e])?;
        self.infer.statements(&body).map_err(type_errors)?;
        if let Some(entry) = &mut self.entry {
            let ExprKind::Block(stmts, tail) = &mut entry.body.kind else {
                unreachable!()
            };
            if let Some(value) = tail.take() {
                stmts.push(Stmt::Expr(*value));
            }
            let ExprKind::Block(next, last) = body.kind else {
                unreachable!()
            };
            stmts.extend(next);
            *tail = last;
            entry.body.span = entry.body.span.cover(body.span);
            entry.body.id = body.id;
            return Ok(());
        }
        self.entry = Some(Function {
            name: REPL_ENTRY.into(),
            name_span: TextRange::empty(body.span.start()),
            type_params: Vec::new(),
            ord: Vec::new(),
            receiver: false,
            params: Vec::new(),
            result: None,
            body,
        });
        Ok(())
    }

    fn replay(&mut self, out: &mut dyn std::io::Write) -> Result<bool, Diagnostic> {
        let Some(entry) = &self.entry else {
            return Ok(false);
        };
        eval::eval_repl(
            &self.functions,
            self.infer.checked(),
            entry,
            out,
            &mut self.replay_bytes,
        )
    }

    /// Checks one input against this session and returns the session that includes it.
    ///
    /// `tree` must be an error-free parse of one input, such as the root returned by
    /// [`syntax::parse_submission`] or [`syntax::parse_file`]. A `FILE` root is a declaration
    /// group. Any other root is lowered as a statement block, and a root that is not a
    /// `BLOCK` is rejected as unsupported.
    ///
    /// On success, returns the new session and whether the final expression was echoed.
    /// Declarations never run code, so the flag is `false` for them.
    ///
    /// # Errors
    ///
    /// Returns the session source with the input appended and the diagnostics, whose spans
    /// index that source. Errors can come from lowering, type checking or the replay. The
    /// receiver is unchanged.
    ///
    /// # Output
    ///
    /// Only output from this input is written to `out`, including any final echo.
    /// Output written before a runtime error stays written.
    pub fn submit(
        &self,
        tree: SyntaxNode,
        out: &mut dyn std::io::Write,
    ) -> Result<(Self, bool), Rejected> {
        let statements = tree.kind() == syntax::SyntaxKind::BLOCK;
        let mut candidate = self.clone();
        candidate.append(&tree.text().to_string(), tree)?;
        let echo = statements
            && candidate.replay(out).map_err(|e| Rejected {
                source: candidate.source.clone(),
                diagnostics: vec![e],
            })?;
        Ok((candidate, echo))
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
        session.statements(&statements("x = f()")).unwrap();
        assert!(session.statements(&statements("y = x; missing")).is_err());
        assert!(session.statements(&statements("y")).is_err());
        session.statements(&statements("x")).unwrap();
    }
}
