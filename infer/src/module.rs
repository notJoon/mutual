use super::*;

#[derive(Debug, Default)]
pub struct Checked {
    types: HashMap<Span, Ty>,
    literals: HashMap<Span, integer::Integer>,
    signatures: HashMap<String, String>,
}

impl Checked {
    pub fn type_at(&self, span: Span) -> Option<&InferredType> {
        self.types.get(&span)
    }

    pub fn literal(&self, span: Span) -> Option<integer::Integer> {
        self.literals.get(&span).copied()
    }

    pub fn signature(&self, name: &str) -> Option<&str> {
        self.signatures.get(name).map(String::as_str)
    }
}

#[derive(Debug)]
pub struct Diagnostic {
    pub kind: Error,
    pub span: Span,
    pub message: String,
}

pub fn check_module(module: &hir::Module) -> Result<Checked, Vec<Diagnostic>> {
    let mut cx = Infer::default();
    let a = cx.fresh();
    let builtin = All(vec![a], arrow(vec![Rigid(a)], Unit).into());
    cx.env.push(("print".into(), builtin, false));

    let mut checked = Checked::default();
    let mut errors = Vec::new();
    let mut bodies = Vec::new();
    for f in &module.functions {
        let ids = cx.bind_types(&f.type_params);
        let signature = (|| {
            let params: Vec<_> = f
                .params
                .iter()
                .map(|(n, t)| Ok((n.clone(), cx.resolve(t)?, false)))
                .collect::<Result<_, Error>>()?;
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
                render(&ty, 0, &mut HashMap::new()).replace("Bool", "bool"),
            );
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
            errors.push(diagnostic(Error::AmbiguousInteger, *span));
        } else {
            for (span, ty) in std::mem::take(&mut cx.types) {
                checked.types.insert(span, cx.zonk(&ty));
            }
            for (span, text) in &cx.literals {
                if let Some(Integer(name)) = checked.types.get(span) {
                    match integer::Integer::parse(name, text) {
                        Some(value) => {
                            checked.literals.insert(*span, value);
                        }
                        None => errors.push(diagnostic(Error::IntegerOutOfRange, *span)),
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
        return Ok(checked)
    }

    Err(errors)
}

fn diagnostic(kind: Error, span: Span) -> Diagnostic {
    Diagnostic {
        message: match kind {
            Error::ArityMismatch => "wrong number of arguments",
            Error::IntegerOutOfRange => "integer literal out of range",
            Error::Mismatch => "incompatible types",
            Error::AmbiguousInteger => "integer type is ambiguous",
            Error::NotMutable => "assignment requires a mutable local",
            Error::BreakOutsideLoop => "break and continue require an enclosing loop",
            Error::UnboundVariable => "name is not in scope",
            Error::OccursCheck => "a type would contain itself",
            Error::SkolemEscape => "a quantified type variable escapes its scope",
            Error::Unsupported => "unsupported expression",
            Error::Parse => "invalid syntax",
            Error::NestingLimit => "nesting limit exceeded",
        }
        .into(),
        kind,
        span,
    }
}
