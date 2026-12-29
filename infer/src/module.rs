use super::*;

#[derive(Clone, Debug, Default)]
/// The resolved expression types, literals, and function signatures of a module.
pub struct Checked {
    targets: HashMap<ExprId, usize>,
    paths: HashMap<ExprId, Vec<usize>>,
    types: Vec<Option<InferredType>>,
    grades: Vec<Option<Grade>>,
    literals: Vec<Option<integer::Integer>>,
    signatures: HashMap<String, String>,
}

impl Checked {
    /// Returns the index of the function a variable or method call refers to. Functions are
    /// numbered in declaration order across every group checked by the same [`Session`].
    /// Returns `None` for local variables, prelude functions, and other expressions.
    pub fn target(&self, id: ExprId) -> Option<usize> {
        self.targets.get(&id).copied()
    }

    /// Returns field indices from the base value to the selected field.
    ///
    /// # Panics
    ///
    /// Panics unless `id` identifies a checked field read or a store with at least one selector.
    pub fn path(&self, id: ExprId) -> &[usize] {
        &self.paths[&id]
    }

    /// Returns the ownership grade of an expression, binding, or [`Pattern::Discard`] wildcard.
    ///
    /// Primitives and function types (`->`) are [`Grade::Copy`]. Tuples and nominal types combine
    /// their declaration grade with the maximum grade of their type arguments. A `forall` binding
    /// takes the grade of its body with its binders treated as unrestricted ([`Grade::Affine`]),
    /// whereas a field read or call uses the instantiated grade at that use site. An unsolved
    /// metavariable counts as `Copy` when constrained by a closure capture and `Affine` otherwise.
    /// Unknown IDs default to `Affine`.
    pub fn grade(&self, id: ExprId) -> Grade {
        self.grades.get(id.0).copied().flatten().unwrap_or_default()
    }

    /// Shorthand for `self.grade(id) == Grade::Copy`.
    pub fn is_copy(&self, id: ExprId) -> bool {
        self.grade(id) == Grade::Copy
    }

    /// Returns the expression or binding type when fully determined.
    pub fn type_at(&self, id: ExprId) -> Option<&InferredType> {
        self.types.get(id.0)?.as_ref()
    }

    /// Returns the checked value of an integer literal.
    pub fn literal(&self, id: ExprId) -> Option<integer::Integer> {
        self.literals.get(id.0).copied().flatten()
    }

    /// Returns the rendered signature of a declared function, or `None` for an unregistered name.
    pub fn signature(&self, name: &str) -> Option<&str> {
        self.signatures.get(name).map(String::as_str)
    }
}

#[derive(Clone, Debug)]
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

/// Checks a module in a fresh [`Session`] and returns its expression types and function signatures.
/// Each binding, expression, and store target must have its own [`ExprId`].
///
/// # Errors
///
/// Returns the diagnostics from [`Session::declarations`], with byte ranges in the input source.
pub fn check_module(module: &hir::Module) -> Result<Checked, Vec<Diagnostic>> {
    let mut session = Session::default();
    session.declarations(module)?;
    Ok(session.checked)
}

/// Declaration bindings and the open statement block of an incremental module.
///
/// Declaration groups and statement fragments are checked one at a time. Each is checked
/// against the bindings accepted before it. The caller must keep [`ExprId`]s unique across the
/// whole session, because every fragment records into one [`Checked`].
///
/// A failed declaration group or statement fragment leaves the session unchanged.
/// A new session provides the `Box` type and the functions `print`, `box`, and `unbox`.
#[derive(Clone)]
pub struct Session {
    entry: Infer,
    checked: Checked,
    functions: usize,
}

impl Default for Session {
    fn default() -> Self {
        let mut entry = Infer::default();
        let b = &mut entry.bindings;
        b.data.insert("Box".into(), (Grade::Affine, vec![false]));
        let mut def = |name: &str, c, f: fn(Ty, Ty) -> (Ty, Ty)| {
            let a = b.parameter(c);
            let (arg, res) = f(Rigid(a), Named("Box".into(), vec![Rigid(a)]));
            let sig = All(vec![a], arrow(vec![arg], res).into());
            b.globals.insert(name.into(), (sig, None));
        };
        def("print", Constraint::UNRESTRICTED, |a, _| (a, Unit));
        def("box", Constraint::ANY, |a, b| (a, b));
        def("unbox", Constraint::ANY, |a, b| (b, a));
        Self {
            entry,
            checked: Checked::default(),
            functions: 0,
        }
    }
}

impl Session {
    /// Returns the resolved expressions of all accepted declarations and statements.
    pub fn checked(&self) -> &Checked {
        &self.checked
    }

    /// Registers a declaration group and checks its bodies against its own signatures and the
    /// earlier groups. Functions in the group can call each other.
    ///
    /// A function without a result type is checked as an entry body whose type is inferred.
    /// It is not registered as a callable function.
    ///
    /// # Errors
    ///
    /// Returns the first data declaration error, such as [`ErrorKind::RecursiveType`] for
    /// an infinite layout. Otherwise collects diagnostics across functions, including
    /// [`ErrorKind::DuplicateFunction`] for a repeated name and [`ErrorKind::Mismatch`]
    /// for a body incompatible with its signature.
    pub fn declarations(&mut self, module: &hir::Module) -> Result<(), Vec<Diagnostic>> {
        let mut cx = Infer {
            bindings: self.entry.bindings.clone(),
            ..Infer::default()
        };
        let mut checked = self.checked.clone();
        let mut errors = Vec::new();
        let mut bodies = Vec::new();
        if let Err(err) = cx.declarations(&module.data) {
            return Err(vec![err]);
        }
        for (index, f) in module.functions.iter().enumerate() {
            let index = self.functions + index;
            let Some(result_type) = &f.result else {
                bodies.push((f, Vec::new(), Vec::new(), None));
                continue;
            };
            if checked.signatures.contains_key(&f.name) {
                errors.push(diagnostic(ErrorKind::DuplicateFunction, f.name_span));
                continue;
            }
            let ids = cx.bind_types(&f.type_params);
            for (n, id) in f.type_params.iter().zip(&ids) {
                if f.ord.contains(n) {
                    cx.bindings.parameters[*id] = Constraint::COMPARABLE;
                }
            }
            let signature = (|| {
                let params: Vec<_> = f
                    .params
                    .iter()
                    .map(|(n, t)| Ok((n.clone(), cx.resolve(t)?, false)))
                    .collect::<Result<_, ErrorKind>>()?;
                let result = cx.resolve(result_type)?;
                let mut ty = arrow(
                    params.iter().map(|(_, t, _)| t.clone()).collect(),
                    result.clone(),
                );
                if !ids.is_empty() {
                    ty = All(ids, ty.into());
                }
                checked.signatures.insert(
                    f.name.clone(),
                    render(&ty, 0, &mut HashMap::new(), &cx.bindings.parameters),
                );
                if f.name.contains("::") {
                    cx.bindings
                        .methods
                        .insert(f.name.clone(), (index, f.receiver));
                }
                cx.bindings
                    .globals
                    .insert(f.name.clone(), (ty, Some(index)));
                Ok((params, result))
            })();

            let vars = std::mem::take(&mut cx.vars);
            match signature {
                Ok((params, result)) => bodies.push((f, vars, params, Some(result))),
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
            for (i, (n, ty, _)) in params.into_iter().enumerate() {
                cx.bind(&hir::Bound(ExprId(f.params.0 .0 + i), n), ty, false);
            }
            cx.return_types.extend(result.clone());
            let body = match result {
                Some(ty) => cx.check(&f.body, &ty),
                None => cx.infer(&f.body).map(|_| ()),
            };
            cx.return_types.clear();
            cx.finish(body, f.body.span, &mut checked, &mut errors);
            for id in cx.recorded.drain(..) {
                cx.types[id.0] = None;
            }
            cx.env.truncate(start);
            cx.first_id += cx.solutions.len();
            cx.constraints.clear();
            cx.solutions.clear();
        }

        cx.take_errors(errors)?;
        self.checked = checked;
        self.entry.bindings = cx.bindings;
        self.functions += module.functions.len();
        Ok(())
    }

    /// Checks the next fragment of the open statement block and returns the session that
    /// accepts it, so the caller can commit only after execution succeeds. Its `let` bindings
    /// stay in scope for later fragments, and a later fragment can determine the type of an
    /// earlier binding as long as that type is unrestricted (`<= Grade::Affine`): unsolved
    /// metavariables from an accepted fragment are clamped against [`Grade::Linear`] because
    /// earlier code was already compiled without linear drop checks. The receiver is unchanged.
    ///
    /// # Errors
    ///
    /// Returns [`ErrorKind::Unsupported`] if `block` is not a block expression, or the type
    /// errors of the fragment. [`ErrorKind::AmbiguousInteger`] means an integer type still
    /// needs an annotation or a suffix at the end of this fragment.
    pub fn with_statements(&self, block: &Expr) -> Result<Self, Vec<Diagnostic>> {
        let ExprKind::Block(stmts, tail) = &block.kind else {
            return Err(vec![diagnostic(ErrorKind::Unsupported, block.span)]);
        };
        let mut candidate = self.clone();
        let cx = &mut candidate.entry;
        let result = cx.block_contents(stmts, tail.as_deref(), None).map(|ty| {
            *cx.type_slot(block.id) = Some(ty);
        });
        let mut errors = Vec::new();
        cx.finish(result, block.span, &mut candidate.checked, &mut errors);
        // Earlier bytecode has already checked unsolved monotypes as unrestricted.
        for (solution, bound) in cx.solutions.iter().zip(&mut cx.constraints) {
            if solution.is_none() {
                bound.usage = bound.usage.min(Grade::Affine);
            }
        }
        candidate.entry.take_errors(errors)?;
        Ok(candidate)
    }
}

impl Infer {
    fn take_errors(&mut self, mut errors: Vec<Diagnostic>) -> Result<(), Vec<Diagnostic>> {
        if let (true, Some(s)) = (errors.is_empty(), self.capture_error.take()) {
            errors.push(diagnostic(ErrorKind::NonCopyCapture, s));
        }
        errors.is_empty().then_some(()).ok_or(errors)
    }

    fn finish(
        &mut self,
        body: Result<(), ErrorKind>,
        span: TextRange,
        checked: &mut Checked,
        errors: &mut Vec<Diagnostic>,
    ) {
        if let Err(kind) = body {
            errors.push(self.error.take().unwrap_or_else(|| diagnostic(kind, span)));
        } else if let Some((_, span)) = self
            .integers
            .iter()
            .find(|(id, _)| matches!(self.zonk(&Meta(*id)), Meta(_)))
        {
            errors.push(diagnostic(ErrorKind::AmbiguousInteger, *span));
        } else {
            for id in std::mem::take(&mut self.recorded) {
                let ty = self.types[id.0].take().unwrap();
                *slot(&mut checked.grades, id) = Some(self.grade(&ty));
                if let Some(resolved) = self.resolved(&ty) {
                    *slot(&mut checked.types, id) = Some(resolved);
                } else {
                    // A later statement can determine the type of an earlier binding.
                    *self.type_slot(id) = Some(ty);
                }
            }
            for (id, span, value) in &self.literals {
                if let Some(InferredType::Integer(ty)) = checked.type_at(*id) {
                    match integer::Integer::new(*ty, *value) {
                        Some(n) => *slot(&mut checked.literals, *id) = Some(n),
                        None => errors.push(diagnostic(ErrorKind::IntegerOutOfRange, *span)),
                    }
                }
            }
        }

        for (ty, n, span) in std::mem::take(&mut self.pattern_integers) {
            if let Integer(t) = self.zonk(&ty) {
                if !t.bounds().contains(&n) {
                    errors.push(diagnostic(ErrorKind::IntegerOutOfRange, span));
                }
            }
        }
        self.integers.clear();
        self.literals.clear();
        checked.paths.extend(self.paths.drain());
        checked.targets.extend(self.targets.drain());
    }
}

pub(super) fn diagnostic(kind: ErrorKind, span: TextRange) -> Diagnostic {
    Diagnostic {
        related: None,
        help: None,
        message: match kind {
            ErrorKind::NonCopyCapture => "closure capture requires a Copy value",
            ErrorKind::LinearField => {
                "a field containing a linear type requires a linear declaration"
            }
            ErrorKind::NonCopyField => "copy declaration requires Copy fields and variant payloads",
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
            ErrorKind::PolymorphicTypeArgument => "type constructor arguments must be monotypes",
            ErrorKind::UnknownType => "unknown type",
            ErrorKind::LinearTypeArgument => {
                "a linear value cannot instantiate a function type parameter"
            }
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
