use super::*;

#[derive(Clone, Debug, Default)]
/// The resolved expression types, literals, and function signatures of a module.
pub struct Checked {
    targets: HashMap<ExprId, usize>,
    adjustments: HashMap<ExprId, Adjustment>,
    array_lengths: HashMap<ExprId, usize>,
    fields: HashMap<ExprId, usize>,
    print_by_value: HashMap<ExprId, bool>,
    panics: std::collections::HashSet<ExprId>,
    types: Vec<Option<InferredType>>,
    grades: Vec<Option<Grade>>,
    referents: HashMap<ExprId, Vec<Referent>>,
    literals: Vec<Option<integer::Integer>>,
    signatures: HashMap<String, String>,
}

/// A view slot, including slots reached through another view.
#[derive(Clone, Debug)]
pub struct Referent {
    /// Tuple field numbers; a dereference is represented by `None`.
    pub path: Vec<Option<usize>>,
    /// Access permission of the view.
    pub mode: Mode,
    /// Ownership grade of the value the view points to.
    pub grade: Grade,
}

impl Infer {
    fn collect_referents(&self, ty: &Ty, path: &mut Vec<Option<usize>>, out: &mut Vec<Referent>) {
        match ty {
            Ref(mode, inner) => {
                out.push(Referent {
                    path: path.clone(),
                    mode: *mode,
                    grade: self.grade(inner),
                });
                path.push(None);
                self.collect_referents(inner, path, out);
                path.pop();
            }
            Tuple(fields) => {
                for (i, field) in fields.iter().enumerate() {
                    path.push(Some(i));
                    self.collect_referents(field, path, out);
                    path.pop();
                }
            }
            All(_, body) => self.collect_referents(body, path, out),
            _ => {}
        }
    }
}

#[cfg(debug_assertions)]
impl Checked {
    /// Verifies the lookup tables used to lower a checked expression.
    #[doc(hidden)]
    pub fn verify_cfg_inputs(&self, e: &Expr) {
        use ExprKind as E;
        match &e.kind {
            E::Field(..) => debug_assert!(
                self.fields.contains_key(&e.id),
                "missing checked field index"
            ),
            E::Method(..) => {
                debug_assert!(self.target(e.id).is_some(), "missing checked method target")
            }
            E::Index { .. } => debug_assert!(
                self.array_len(e.id).is_some(),
                "missing checked index extent"
            ),
            E::For(f) if f.end.is_none() => {
                debug_assert!(self.array_len(e.id).is_some(), "missing checked for extent")
            }
            E::App(f, _)
                if matches!(&f.kind, E::Var(n) if n == "len")
                    && self.grades.get(f.id.0).copied().flatten().is_none() =>
            {
                debug_assert!(self.array_len(e.id).is_some(), "missing checked len extent");
            }
            _ => {}
        }
        hir::visit_children(e, |child| self.verify_cfg_inputs(child));
    }
}

impl Checked {
    /// Implicit place conversion selected for this occurrence.
    pub fn adjustment(&self, id: ExprId) -> Option<Adjustment> {
        self.adjustments.get(&id).copied()
    }

    /// Returns the index of the function a variable or method call refers to. Functions are
    /// numbered in declaration order across every group checked by the same [`Session`].
    /// Returns `None` for local variables, prelude functions, and other expressions.
    pub fn target(&self, id: ExprId) -> Option<usize> {
        self.targets.get(&id).copied()
    }

    /// For a known prelude print call, whether its callee annotation requires passing by value.
    pub fn print_by_value(&self, id: ExprId) -> Option<bool> {
        self.print_by_value.get(&id).copied()
    }

    /// Whether the call is a direct prelude `panic` call, which diverges.
    pub fn panics(&self, id: ExprId) -> bool {
        self.panics.contains(&id)
    }

    /// Fixed extent for a checked index or intrinsic length call.
    pub fn array_len(&self, id: ExprId) -> Option<usize> {
        self.array_lengths.get(&id).copied()
    }

    /// Returns the field index selected by this projection.
    ///
    /// # Panics
    ///
    /// Panics unless `id` identifies a checked field projection.
    pub fn field_index(&self, id: ExprId) -> usize {
        self.fields[&id]
    }

    /// Returns the ownership grade of an expression, binding, or [`Pattern::Discard`] wildcard.
    ///
    /// Primitives and function types (`->`) are [`Grade::Copy`]. Tuples and nominal types combine
    /// their declaration grade with the maximum grade of their type arguments. A `for<..>` binding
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

    /// View targets and their grades, including nested tuple projections and dereferences.
    pub fn referents(&self, id: ExprId) -> &[Referent] {
        self.referents.get(&id).map_or(&[], Vec::as_slice)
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
    pub help: Option<Box<str>>,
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
/// A new session provides the `Box` type and the functions `print`, `box`, `unbox`, and `panic`.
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
        let info = DataInfo {
            grade: Grade::Affine,
            ordered: vec![false],
            stored: vec![true],
        };
        b.data.insert(Name::boxed(), info);
        let mut def = |name: &str, c, f: fn(Ty, Ty) -> (Vec<Ty>, Ty)| {
            let a = b.parameter(c, "a");
            let (args, res) = f(Rigid(a), Named(Name::boxed(), vec![Rigid(a)]));
            let sig = All(vec![a], arrow(args, res).into());
            b.globals.insert(name.into(), (sig, None));
        };
        def("print", Constraint::UNRESTRICTED, |a, _| (vec![a], Unit));
        def("box", Constraint::VIEW_FREE, |a, b| (vec![a], b));
        def("unbox", Constraint::VIEW_FREE, |a, b| (vec![b], a));
        def("panic", Constraint::ANY, |a, _| (vec![], a));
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
            #[cfg(debug_assertions)]
            fragment_start: self.checked.grades.len(),
            ..Infer::default()
        };
        let mut checked = self.checked.clone();
        let mut errors = Vec::new();
        let mut bodies = Vec::new();
        if let Err(err) = cx.declarations(&module.data) {
            return Err(vec![err]);
        }
        for (position, f) in module.functions.iter().enumerate() {
            let index = self.functions + position;
            let Some(result_type) = &f.result else {
                bodies.push((f, Vec::new(), Vec::new(), None));
                continue;
            };
            let duplicate = match &f.owner {
                Some(owner) => (cx.bindings.methods).contains_key(&(owner.clone(), f.name.clone())),
                None => checked.signatures.contains_key(&f.name),
            };
            if duplicate {
                let mut d = diagnostic(ErrorKind::DuplicateFunction, f.name_span);
                d.message = format!("function `{}` is defined more than once", f.name);
                d.related = module.functions[..position]
                    .iter()
                    .find(|g| g.name == f.name && g.owner == f.owner)
                    .map(|g| (g.name_span, "first defined here"));
                errors.push(d);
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
                checked.signatures.insert(f.name.clone(), cx.type_text(&ty));
                match &f.owner {
                    Some(owner) => {
                        let key = (owner.clone(), f.name.clone());
                        cx.bindings.methods.insert(key, (ty, index, f.receiver));
                    }
                    None => {
                        cx.bindings
                            .globals
                            .insert(f.name.clone(), (ty, Some(index)));
                    }
                }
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
                cx.bind(
                    &hir::Bound(ExprId(f.params.0 .0 + i), n),
                    ty,
                    hir::Binding::Immutable,
                );
            }
            cx.return_types.extend(result.clone());
            let body = match result {
                Some(ty) => cx.check(&f.body, &ty),
                None => cx.infer(&f.body).map(|_| ()),
            };
            debug_assert!(
                cx.loops.is_empty() && cx.return_types.len() == usize::from(f.result.is_some()),
                "function body leaked inference state"
            );
            cx.return_types.clear();
            cx.finish(body, f.body.span, &mut checked, &mut errors);
            cx.describe_capture();
            cx.captures.clear();
            for id in cx.recorded.drain(..) {
                cx.types[id.0] = None;
            }
            cx.env.truncate(start);
            cx.first_id += cx.solutions.len();
            cx.constraints.clear();
            cx.solutions.clear();
            cx.holes.clear();
        }

        cx.take_errors(errors)?;
        debug_assert!(
            (cx.bindings.globals.values().map(|(ty, _)| ty))
                .chain(cx.bindings.methods.values().map(|(ty, _, _)| ty))
                .all(|ty| !ty.any(&mut |t| matches!(t, Meta(_))))
                && cx.bindings.constructors.values().all(|c| c
                    .fields
                    .iter()
                    .all(|ty| !ty.any(&mut |t| matches!(t, Meta(_))))),
            "declaration group retained a meta"
        );
        self.checked = checked;
        self.entry.bindings = cx.bindings;
        self.functions += module.functions.len();
        Ok(())
    }

    /// Checks the next fragment of the open statement block and returns the session that
    /// accepts it, so the caller can commit only after execution succeeds. Its `let` bindings
    /// stay in scope for later fragments, and a later fragment can determine the type of an
    /// earlier binding. Unsolved metavariables may only become view-free types of at most
    /// affine grade, matching the borrow and drop checks compiled for the earlier fragment.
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
        #[cfg(debug_assertions)]
        {
            cx.fragment_start = self.checked.grades.len();
        }
        let result = cx.block_contents(stmts, tail.as_deref(), None).map(|ty| {
            *cx.type_slot(block.id) = Some(ty);
        });
        let mut errors = Vec::new();
        cx.finish(result, block.span, &mut candidate.checked, &mut errors);
        // Earlier bytecode has already checked unsolved monotypes as unrestricted.
        for (solution, bound) in cx.solutions.iter().zip(&mut cx.constraints) {
            if solution.is_none() {
                bound.usage = bound.usage.min(Grade::Affine);
                bound.view_free = true;
            }
        }
        candidate.entry.take_errors(errors)?;
        Ok(candidate)
    }
}

impl Infer {
    fn take_errors(&mut self, mut errors: Vec<Diagnostic>) -> Result<(), Vec<Diagnostic>> {
        self.describe_capture();
        if let (true, Some(d)) = (errors.is_empty(), self.capture_diagnostic.take()) {
            errors.push(d);
        }
        errors.is_empty().then_some(()).ok_or(errors)
    }

    // Names the captured variable while the solutions that determine its type are alive.
    fn describe_capture(&mut self) {
        let Some(site) = self.capture_error.take() else {
            return;
        };
        let mut d = diagnostic(ErrorKind::NonCopyCapture, site);
        if let Some((_, name, ty)) = self.captures.iter().rfind(|(s, _, _)| *s == site) {
            let ty = self.zonk(ty);
            let text = self.type_text(&ty);
            d.message = if ty.holds_view() {
                format!("closure captures `{name}`, whose type `{text}` holds a view")
            } else {
                format!("closure captures `{name}` of non-Copy type `{text}`")
            };
        }
        self.capture_diagnostic.get_or_insert(d);
    }

    fn finish(
        &mut self,
        body: Result<(), ErrorKind>,
        span: TextRange,
        checked: &mut Checked,
        errors: &mut Vec<Diagnostic>,
    ) {
        let index_defaults = std::mem::take(&mut self.index_defaults);
        let body = body.and_then(|()| {
            loop {
                let remaining = self.pending.len() + self.reborrows.len();
                for p in std::mem::take(&mut self.pending) {
                    self.resolve_obligation(p)?;
                }
                self.propagate_reborrows()?;
                if remaining == self.pending.len() + self.reborrows.len() {
                    if self.reborrows.is_empty() {
                        break;
                    }
                    // Default a shared requirement before equating two unknown modes.
                    let i = self
                        .reborrows
                        .iter()
                        .position(|arg| matches!(self.zonk(&arg.param), Ref(Mode::Shared, _)))
                        .unwrap_or(0);
                    let arg = self.reborrows.remove(i);
                    self.reborrow(arg, false)?;
                }
            }
            // Each unresolved access has an earlier obligation that diagnoses its base.
            for p in std::mem::take(&mut self.pending) {
                if let Obligation::Type {
                    operation,
                    source,
                    subject,
                    span,
                    ..
                } = p
                {
                    return self
                        .operation_type(operation, self.zonk(&source), &subject, span)
                        .map(|_| ());
                }
            }
            for id in index_defaults {
                let index = self.zonk(&Meta(id));
                if matches!(index, Meta(_)) {
                    self.unify(&index, &Integer(IntTy::Isize))?;
                }
            }
            Ok(())
        });
        for (id, ty) in std::mem::take(&mut self.reborrow_types) {
            if let Ref(mode, _) = self.zonk(&ty) {
                self.adjustments.insert(id, Adjustment::Reborrow(mode));
            }
        }
        if let Err(kind) = body {
            self.pending.clear();
            self.reborrows.clear();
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
                let zonked = self.zonk(&ty);
                if zonked.holds_view() {
                    let referents = checked.referents.entry(id).or_default();
                    referents.clear();
                    self.collect_referents(&zonked, &mut Vec::new(), referents);
                }
                if let Some(resolved) = self.resolved(&zonked) {
                    *slot(&mut checked.types, id) = Some(resolved);
                } else {
                    // A later statement can determine the type of an earlier binding.
                    self.types[id.0] = Some(ty);
                    self.recorded.push(id);
                }
            }
            for (id, span, value) in &self.literals {
                if let Some(InferredType::Integer(ty)) = checked.type_at(*id) {
                    match integer::Integer::new(*ty, *value) {
                        Some(n) => *slot(&mut checked.literals, *id) = Some(n),
                        None => errors.push(out_of_range(*value, *ty, *span)),
                    }
                }
            }
        }

        for (ty, n, span) in std::mem::take(&mut self.pattern_integers) {
            if let Integer(t) = self.zonk(&ty) {
                if !t.bounds().contains(&n) {
                    errors.push(out_of_range(n, t, span));
                }
            }
        }
        self.integers.clear();
        self.literals.clear();
        checked.adjustments.extend(self.adjustments.drain());
        checked.array_lengths.extend(self.array_lengths.drain());
        checked.fields.extend(self.fields.drain());
        checked.print_by_value.extend(self.print_by_value.drain());
        checked.panics.extend(self.panics.drain());
        checked.targets.extend(self.targets.drain());
    }
}

pub(super) fn out_of_range(value: i128, ty: IntTy, span: TextRange) -> Diagnostic {
    let bounds = ty.bounds();
    Diagnostic {
        message: format!(
            "`{value}` is out of range for `{}` ({}..={})",
            ty.name(),
            bounds.start(),
            bounds.end()
        ),
        ..diagnostic(ErrorKind::IntegerOutOfRange, span)
    }
}

pub(super) fn diagnostic(kind: ErrorKind, span: TextRange) -> Diagnostic {
    Diagnostic {
        related: None,
        help: match kind {
            ErrorKind::AmbiguousInteger => Some(
                "add a suffix such as `0u8`, or annotate the type, for example `(e : u8)`".into(),
            ),
            ErrorKind::BorrowedTemporary => Some("bind it to a local first".into()),
            _ => None,
        },
        message: match kind {
            ErrorKind::InvalidView => "view is not permitted in this type",
            ErrorKind::NonCopyCapture => "closure capture requires a Copy value free of views",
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
            ErrorKind::NotIterable => "loop source is not iterable",
            ErrorKind::Mismatch => "incompatible types",
            ErrorKind::AmbiguousInteger => "integer type is ambiguous",
            ErrorKind::SharedReborrow => "cannot reborrow a shared view as exclusive",
            ErrorKind::BorrowedTemporary => "cannot borrow a temporary value",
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
