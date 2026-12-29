use super::*;

#[derive(Debug, Default)]
/// The resolved expression types, literals, and function signatures of a module.
pub struct Checked {
    targets: HashMap<ExprId, usize>,
    paths: HashMap<ExprId, Vec<usize>>,
    types: Vec<Option<InferredType>>,
    literals: Vec<Option<integer::Integer>>,
    signatures: HashMap<String, String>,
}

impl Checked {
    /// Returns the resolved method function index.
    pub fn target(&self, id: ExprId) -> Option<usize> {
        self.targets.get(&id).copied()
    }

    /// Returns the field indices for a read or store.
    pub fn path(&self, id: ExprId) -> &[usize] {
        &self.paths[&id]
    }

    /// Returns the expression type when fully determined.
    pub fn type_at(&self, id: ExprId) -> Option<&InferredType> {
        self.types.get(id.0)?.as_ref()
    }

    /// Returns the checked value of an integer literal.
    pub fn literal(&self, id: ExprId) -> Option<integer::Integer> {
        self.literals.get(id.0).copied().flatten()
    }

    /// Returns the rendered signature of a named function.
    pub fn signature(&self, name: &str) -> Option<&str> {
        self.signatures.get(name).map(String::as_str)
    }
}

#[derive(Debug)]
/// Describes a type checking error at its source location.
pub struct Diagnostic {
    /// Identifies the type error.
    pub kind: ErrorKind,
    /// Locates the error in bytes.
    pub span: TextRange,
    /// Describes the error for the user.
    pub message: String,
    /// Secondary source range and its explanatory label.
    pub related: Option<(TextRange, &'static str)>,
    /// Suggested correction, when available.
    pub help: Option<&'static str>,
}

/// Checks a module whose expressions each have a unique identifier.
pub fn check_module(module: &hir::Module) -> Result<Checked, Vec<Diagnostic>> {
    let mut cx = Infer::default();
    let a = cx.fresh();
    let builtin = All(vec![a], arrow(vec![Rigid(a)], Unit).into());
    cx.globals.insert("print".into(), builtin);
    let boxed = Named("Box".into(), vec![Rigid(a)]);
    cx.globals.insert(
        "box".into(),
        All(vec![a], arrow(vec![Rigid(a)], boxed.clone()).into()),
    );
    cx.globals.insert(
        "unbox".into(),
        All(vec![a], arrow(vec![boxed], Rigid(a)).into()),
    );

    let mut checked = Checked::default();
    let mut errors = Vec::new();
    let mut bodies = Vec::new();
    if let Err(err) = cx.declarations(&module.data) {
        return Err(vec![err]);
    }
    for (index, f) in module.functions.iter().enumerate() {
        if checked.signatures.contains_key(&f.name) {
            errors.push(diagnostic(ErrorKind::DuplicateFunction, f.name_span));
            continue;
        }
        let ids = cx.bind_types(&f.type_params);
        for (n, id) in f.type_params.iter().zip(&ids) {
            if f.ord.contains(n) {
                cx.ordered.insert(*id);
            }
        }
        let signature = (|| {
            let params: Vec<_> = f
                .params
                .iter()
                .map(|(n, t)| Ok((n.clone(), cx.resolve(t)?, false)))
                .collect::<Result<_, ErrorKind>>()?;
            let result = cx.resolve(&f.result)?;
            let mut ty = arrow(
                params.iter().map(|(_, t, _)| t.clone()).collect(),
                result.clone(),
            );
            if !ids.is_empty() {
                ty = All(ids, ty.into());
            }
            checked.signatures.insert(
                f.name.clone(),
                render(&ty, 0, &mut HashMap::new(), &cx.ordered),
            );
            if f.name.contains("::") {
                cx.methods.insert(f.name.clone(), (index, f.receiver));
            }
            cx.globals.insert(f.name.clone(), ty);
            Ok((params, result))
        })();

        let vars = std::mem::take(&mut cx.vars);
        match signature {
            Ok((params, result)) => bodies.push((f, vars, params, result)),
            Err(kind) => errors.push(
                cx.error
                    .take()
                    .unwrap_or_else(|| diagnostic(kind, f.name_span)),
            ),
        }
    }

    for (f, vars, params, result) in bodies {
        let start = cx.env.len();
        cx.diverges = false;
        cx.vars = vars;
        cx.env.extend(params);
        cx.result = Some(result.clone());
        if let Err(kind) = cx.check(&f.body, &result) {
            errors.push(
                cx.error
                    .take()
                    .unwrap_or_else(|| diagnostic(kind, f.body.span)),
            );
        } else if let Some((_, span)) = cx
            .integers
            .iter()
            .find(|(id, _)| matches!(cx.zonk(&Meta(*id)), Meta(_)))
        {
            errors.push(diagnostic(ErrorKind::AmbiguousInteger, *span));
        } else {
            for id in std::mem::take(&mut cx.recorded) {
                let ty = cx.types[id.0].take().unwrap();
                *slot(&mut checked.types, id) = cx.resolved(&ty);
            }
            for (id, span, value) in &cx.literals {
                if let Some(InferredType::Integer(ty)) = checked.type_at(*id) {
                    match integer::Integer::new(*ty, *value) {
                        Some(n) => *slot(&mut checked.literals, *id) = Some(n),
                        None => errors.push(diagnostic(ErrorKind::IntegerOutOfRange, *span)),
                    }
                }
            }
        }

        for (ty, n, span) in std::mem::take(&mut cx.pattern_integers) {
            if let Integer(t) = cx.zonk(&ty) {
                if !t.bounds().contains(&n) {
                    errors.push(diagnostic(ErrorKind::IntegerOutOfRange, span));
                }
            }
        }
        for id in cx.recorded.drain(..) {
            cx.types[id.0] = None;
        }
        cx.literals.clear();
        cx.env.truncate(start);
        cx.integers.clear();
        cx.first_id += cx.solutions.len();
        cx.constraints.clear();
        cx.solutions.clear();
    }

    if errors.is_empty() {
        checked.paths = cx.paths;
        checked.targets = cx.targets;
        return Ok(checked);
    }

    Err(errors)
}

pub(super) fn diagnostic(kind: ErrorKind, span: TextRange) -> Diagnostic {
    Diagnostic {
        related: None,
        help: None,
        message: match kind {
            ErrorKind::NonExhaustive => "match does not cover all values",
            ErrorKind::MissingField => "missing field",
            ErrorKind::DuplicateField => "duplicate field",
            ErrorKind::UnknownField => "unknown field",
            ErrorKind::DuplicateConstructor => "duplicate constructor",
            ErrorKind::RecursiveType => "recursive type has infinite size",
            ErrorKind::RefutableBinding => "binding requires an irrefutable pattern",
            ErrorKind::UnknownMethod => "unknown method",
            ErrorKind::UnknownReceiver => "receiver type requires an annotation",
            ErrorKind::DuplicateFunction => "duplicate function definition",
            ErrorKind::ArityMismatch => "wrong number of arguments",
            ErrorKind::IntegerOutOfRange => "integer literal out of range",
            ErrorKind::UnknownType => "unknown type",
            ErrorKind::Mismatch => "incompatible types",
            ErrorKind::AmbiguousInteger => "integer type is ambiguous",
            ErrorKind::NotMutable => "assignment requires a mutable local",
            ErrorKind::BreakOutsideLoop => "break and continue require an enclosing loop",
            ErrorKind::UnboundVariable => "name is not in scope",
            ErrorKind::OccursCheck => "a type would contain itself",
            ErrorKind::SkolemEscape => "a quantified type variable escapes its scope",
            ErrorKind::Unsupported => "unsupported expression",
        }
        .into(),
        kind,
        span,
    }
}
