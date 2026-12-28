use super::*;

#[derive(Debug, Default)]
/// The resolved expression types, literals, and function signatures of a module.
pub struct Checked {
    types: HashMap<ExprId, InferredType>,
    literals: HashMap<ExprId, integer::Integer>,
    signatures: HashMap<String, String>,
}

impl Checked {
    /// Returns the expression type when fully determined.
    pub fn type_at(&self, id: ExprId) -> Option<&InferredType> {
        self.types.get(&id)
    }

    /// Returns the checked value of an integer literal.
    pub fn literal(&self, id: ExprId) -> Option<integer::Integer> {
        self.literals.get(&id).copied()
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
    cx.env.push(("print".into(), builtin, false));

    let mut checked = Checked::default();
    let mut errors = Vec::new();
    let mut bodies = Vec::new();
    for f in &module.functions {
        if checked.signatures.contains_key(&f.name) {
            errors.push(diagnostic(ErrorKind::DuplicateFunction, f.name_span));
            continue;
        }
        let ids = cx.bind_types(&f.type_params);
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
            checked
                .signatures
                .insert(f.name.clone(), render(&ty, 0, &mut HashMap::new()));
            cx.env.push((f.name.clone(), ty, false));
            Ok((params, result))
        })();

        let vars = std::mem::take(&mut cx.vars);
        match signature {
            Ok((params, result)) => bodies.push((f, vars, params, result)),
            Err(kind) => errors.push(diagnostic(kind, f.body.span)),
        }
    }

    for (f, vars, params, result) in bodies {
        let start = cx.env.len();
        cx.vars = vars;
        cx.env.extend(params);
        cx.result = Some(result.clone());
        if let Err(kind) = cx.check(&f.body, &result) {
            errors.push(diagnostic(
                kind,
                cx.error_span.take().unwrap_or(f.body.span),
            ));
        } else if let Some((_, span)) = cx
            .integers
            .iter()
            .find(|(id, _)| matches!(cx.zonk(&Meta(*id)), Meta(_)))
        {
            errors.push(diagnostic(ErrorKind::AmbiguousInteger, *span));
        } else {
            for (id, ty) in std::mem::take(&mut cx.types) {
                if let Some(ty) = cx.zonk(&ty).resolved() {
                    checked.types.insert(id, ty);
                }
            }
            for (id, span, text) in &cx.literals {
                if let Some(InferredType::Integer(ty)) = checked.types.get(id) {
                    match text
                        .parse()
                        .ok()
                        .and_then(|v| integer::Integer::new(*ty, v))
                    {
                        Some(value) => {
                            checked.literals.insert(*id, value);
                        }
                        None => errors.push(diagnostic(ErrorKind::IntegerOutOfRange, *span)),
                    }
                }
            }
        }

        cx.types.clear();
        cx.literals.clear();
        cx.env.truncate(start);
        cx.integers.clear();
        cx.constraints.clear();
        cx.solutions.clear();
    }

    if errors.is_empty() {
        return Ok(checked);
    }

    Err(errors)
}

fn diagnostic(kind: ErrorKind, span: TextRange) -> Diagnostic {
    Diagnostic {
        related: None,
        help: None,
        message: match kind {
            ErrorKind::DuplicateFunction => "duplicate function definition",
            ErrorKind::ArityMismatch => "wrong number of arguments",
            ErrorKind::IntegerOutOfRange => "integer literal out of range",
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
