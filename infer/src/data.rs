use super::*;
use hir::Data;
use std::collections::HashSet;

#[derive(Clone)]
pub(super) struct Constructor {
    shape: Shape,
    params: Vec<usize>,
    pub(super) fields: Vec<Ty>,
    pub(super) owner: Name,
}

impl Constructor {
    pub(super) fn fields(&self, args: &[Ty]) -> Vec<Ty> {
        let replacements = self
            .params
            .iter()
            .copied()
            .zip(args.iter().cloned())
            .collect();
        self.fields.iter().map(|t| t.subst(&replacements)).collect()
    }

    pub(super) fn is_record(&self) -> bool {
        matches!(self.shape, Shape::Record(..))
    }
}

enum Inline {
    Nominal(Name, TextRange),
    Parameter(usize),
}

// The declaration a type name in a declaration refers to: the module's, or else the prelude's.
fn declared(known: &HashMap<Name, DataInfo>, n: &str) -> Name {
    let module = Name::module(n);
    if known.contains_key(&module) {
        return module;
    }
    Name::prelude(n)
}

// A nominal argument contributes to size only if its corresponding parameter is stored inline.
fn inline_names<'a>(
    t: &'a Type,
    known: &HashMap<Name, DataInfo>,
    used: &HashMap<Name, HashSet<usize>>,
    scope: &mut Vec<&'a str>,
    names: &mut Vec<Inline>,
) {
    match t {
        Type::Name(n, s) => match scope.iter().rposition(|p| *p == n) {
            Some(i) => names.push(Inline::Parameter(i)),
            None => names.push(Inline::Nominal(declared(known, n), *s)),
        },
        Type::Apply(n, s, args) => {
            let n = declared(known, n);
            inline_arguments(n, *s, args, known, used, scope, names);
        }
        Type::Declared(n, s, args) => {
            inline_arguments((**n).clone(), *s, args, known, used, scope, names);
        }
        Type::Array { element, len } => {
            if *len != 0 {
                inline_names(element, known, used, scope, names);
            }
        }
        Type::Tuple(ts) => {
            for t in ts {
                inline_names(t, known, used, scope, names);
            }
        }
        Type::Forall(params, body) => {
            let start = scope.len();
            scope.extend(params.iter().map(String::as_str));
            inline_names(body, known, used, scope, names);
            scope.truncate(start);
        }
        Type::Ref(..) | Type::Unit | Type::Hole(_) | Type::Arrow(..) | Type::Field(..) => {}
    }
}

fn inline_arguments<'a>(
    n: Name,
    s: TextRange,
    args: &'a [Type],
    known: &HashMap<Name, DataInfo>,
    used: &HashMap<Name, HashSet<usize>>,
    scope: &mut Vec<&'a str>,
    names: &mut Vec<Inline>,
) {
    let indices = used.get(&n);
    names.push(Inline::Nominal(n, s));
    if let Some(indices) = indices {
        for (i, a) in args.iter().enumerate() {
            if indices.contains(&i) {
                inline_names(a, known, used, scope, names);
            }
        }
    }
}

// A cycle implies infinite size only through inline fields, including those of later declarations.
fn finite_layouts(
    data: &[Data],
    known: &HashMap<Name, DataInfo>,
    used: &mut HashMap<Name, HashSet<usize>>,
) -> Result<(), Diagnostic> {
    let mut edges = HashMap::new();
    loop {
        let mut changed = false;
        for d in data {
            let mut scope = d.params.iter().map(String::as_str).collect();
            let mut names = Vec::new();
            for (_, fields) in &d.constructors {
                for t in fields {
                    inline_names(t, known, used, &mut scope, &mut names);
                }
            }
            let mut dependencies = Vec::new();
            for name in names {
                match name {
                    Inline::Nominal(n, span) => dependencies.push((n, span)),
                    Inline::Parameter(i) if i < d.params.len() => {
                        changed |= used.entry(d.name.clone()).or_default().insert(i);
                    }
                    Inline::Parameter(_) => {}
                }
            }
            edges.insert(&d.name, dependencies);
        }
        if !changed {
            break;
        }
    }

    fn visit<'a>(
        n: &'a Name,
        edges: &'a HashMap<&Name, Vec<(Name, TextRange)>>,
        visiting: &mut HashSet<&'a Name>,
        done: &mut HashSet<&'a Name>,
    ) -> Result<(), Diagnostic> {
        if done.contains(n) {
            return Ok(());
        }
        visiting.insert(n);
        if let Some(next) = edges.get(n) {
            for (m, span) in next {
                let span = *span;
                if visiting.contains(m) {
                    return Err(module::diagnostic(ErrorKind::RecursiveType, span));
                }
                visit(m, edges, visiting, done)?;
            }
        }
        visiting.remove(n);
        done.insert(n);
        Ok(())
    }
    let mut done = HashSet::new();
    for d in data {
        visit(&d.name, &edges, &mut HashSet::new(), &mut done)?;
    }
    Ok(())
}

#[derive(Default)]
struct Inhabitance {
    active: HashSet<(Name, Vec<bool>)>,
    known: HashMap<(Name, Vec<bool>), bool>,
    cycle_hits: usize,
}

impl Infer {
    pub(super) fn declarations(&mut self, data: &[Data]) -> Result<(), Diagnostic> {
        for d in data {
            let ordered = d.params.iter().map(|p| d.ord.contains(p)).collect();
            // A parameter no field mentions holds no value, so it does not affect the grade.
            let stored = d
                .params
                .iter()
                .map(|p| {
                    d.constructors
                        .iter()
                        .flat_map(|(_, f)| f)
                        .any(|t| t.mentions(p))
                })
                .collect();
            let info = DataInfo {
                grade: d.grade,
                ordered,
                stored,
            };
            self.bindings.data.insert(d.name.clone(), info);
        }
        for d in data {
            let ids = self.bind_types(&d.params);
            for (&id, &ord) in ids.iter().zip(&self.bindings.data[&d.name].ordered) {
                let mut c = [Constraint::VIEW_FREE, Constraint::COMPARABLE][usize::from(ord)];
                if d.grade == Grade::Copy {
                    c.usage = Grade::Copy;
                }
                self.bindings.parameters[id] = c;
            }
            for (shape, fields) in &d.constructors {
                let fields: Vec<_> = fields
                    .iter()
                    .map(|t| self.resolve(t))
                    .collect::<Result<_, _>>()
                    .map_err(|k| {
                        self.error
                            .take()
                            .unwrap_or_else(|| module::diagnostic(k, d.span))
                    })?;
                if fields.iter().any(|t| t.any(&mut |p| matches!(p, Ref(..)))) {
                    return Err(module::diagnostic(ErrorKind::InvalidView, d.span));
                }
                if d.grade == Grade::Copy && fields.iter().any(|t| self.grade(t) != Grade::Copy) {
                    return Err(module::diagnostic(ErrorKind::NonCopyField, d.span));
                }
                let (Shape::Record(n, _) | Shape::Variant(n)) = shape else {
                    unreachable!()
                };
                self.bindings.constructors.insert(
                    n.clone(),
                    Constructor {
                        shape: shape.clone(),
                        params: ids.clone(),
                        owner: d.name.clone(),
                        fields,
                    },
                );
            }
            // Switching parameters to `Copy` after checking constructors makes `self.grade(t)`
            // test parameter-independent linearity for the promotion fixed point below.
            for &id in &ids {
                self.bindings.parameters[id].usage = Grade::Copy;
            }
            self.vars.clear();
        }
        // Generic `Affine` wrappers with fixed linear fields promote to `Linear`. Non-generic
        // declarations also scan inside `->` (`Grade::Copy`) so hidden linear mentions are caught.
        while let Some(d) = data.iter().find(|d| {
            self.bindings.data[&d.name].grade != Grade::Linear
                && self.bindings.constructors.values().any(|c| {
                    c.owner == d.name
                        && c.fields.iter().any(|t| {
                            self.grade(t) == Grade::Linear
                                || d.params.is_empty() && self.holds_linear(t)
                        })
                })
        }) {
            if d.params.is_empty() {
                return Err(module::diagnostic(ErrorKind::LinearField, d.span));
            }
            self.bindings.data.get_mut(&d.name).unwrap().grade = Grade::Linear;
        }
        finite_layouts(data, &self.bindings.data, &mut self.bindings.inline_params)
    }

    // Whether a linear declaration occurs in `t`, under arrows too, skipping the arguments of
    // phantom parameters, which hold no value.
    fn holds_linear(&self, t: &Ty) -> bool {
        match t {
            Named(n, args) => {
                let info = &self.bindings.data[n];
                info.grade == Grade::Linear
                    || args
                        .iter()
                        .zip(&info.stored)
                        .any(|(a, &s)| s && self.holds_linear(a))
            }
            Tuple(ts) => ts.iter().any(|t| self.holds_linear(t)),
            Arr(ps, r) => ps.iter().any(|t| self.holds_linear(t)) || self.holds_linear(r),
            Array { element: t, .. } | Ref(_, t) | All(_, t) => self.holds_linear(t),
            _ => false,
        }
    }

    pub(super) fn fail<T>(&mut self, kind: ErrorKind, span: TextRange) -> Result<T, ErrorKind> {
        self.error = Some(module::diagnostic(kind, span));
        Err(kind)
    }

    pub(super) fn unknown_type(&mut self, name: &str, span: TextRange) -> ErrorKind {
        let names = self.bindings.data.keys().map(|n| n.text.as_str());
        let help = similar_name(name, names).map(|n| format!("did you mean `{n}`?").into());
        self.describe_error(
            ErrorKind::UnknownType,
            span,
            format!("unknown type `{name}`"),
            help,
        )
    }

    pub(super) fn record_labels(&self, owner: &Name) -> &[String] {
        match self.bindings.constructors.get(owner).map(|c| &c.shape) {
            Some(Shape::Record(_, labels)) => labels,
            _ => &[],
        }
    }

    // Nominal arguments are monotypes (§7.4), so their variance cannot affect subsumption.
    pub(super) fn nominal(
        &mut self,
        n: &str,
        s: TextRange,
        args: &[Type],
    ) -> Result<Ty, ErrorKind> {
        let Some(name) = self.type_named(n) else {
            return Err(self.unknown_type(n, s));
        };
        self.declared(name, s, args)
    }

    pub(super) fn declared(
        &mut self,
        name: Name,
        s: TextRange,
        args: &[Type],
    ) -> Result<Ty, ErrorKind> {
        let bounds = &self.bindings.data[&name].ordered;
        if bounds.len() != args.len() {
            let message = format!(
                "`{}` expects {} but {} {} supplied",
                self.type_name(&name),
                count(bounds.len(), "type argument"),
                args.len(),
                was(args.len())
            );
            return Err(self.describe_error(ErrorKind::ArityMismatch, s, message, None));
        }
        let mut types = Vec::with_capacity(args.len());
        for (i, arg) in args.iter().enumerate() {
            let t = self.resolve(arg)?;
            self.constrain(&t, Constraint::VIEW_FREE)?;
            if t.contains_forall() {
                return self.fail(ErrorKind::PolymorphicTypeArgument, s);
            }
            if self.bindings.data[&name].ordered[i] {
                self.constrain(&t, Constraint::COMPARABLE)?;
            }
            types.push(t);
        }
        Ok(Named(name, types))
    }

    // Each constructor use gets its own monotype arguments, as in instDataCon (§7.4).
    pub(super) fn constructor(&mut self, n: &Name) -> (Vec<Ty>, Ty) {
        let params = self.bindings.constructors[n].params.clone();
        let args = params
            .iter()
            .map(|p| {
                let id = self.fresh();
                self.constraints[id - self.first_id] = Constraint::VIEW_FREE;
                if self.bindings.parameters[*p].numeric == Numeric::Comparable {
                    self.constraints[id - self.first_id] = Constraint::COMPARABLE;
                }
                Meta(id)
            })
            .collect::<Vec<_>>();
        let c = &self.bindings.constructors[n];
        (c.fields(&args), Named(c.owner.clone(), args))
    }

    pub(super) fn product(
        &mut self,
        shape: &Shape,
        args: &[(usize, Expr)],
        expected: Option<&Ty>,
        span: TextRange,
    ) -> Result<Ty, ErrorKind> {
        // A tuple or array literal of another shape, or under an integer or comparison bound,
        // fails anyway, so its elements are inferred first and the mismatch shows their types.
        let mismatched = match (shape, expected) {
            (Shape::Tuple, Some(Tuple(fields))) => fields.len() != args.len(),
            (Shape::Array, Some(Array { len, .. })) => *len != args.len(),
            (Shape::Tuple | Shape::Array, Some(Meta(i))) => {
                self.meta_constraint(*i).numeric != Numeric::None
            }
            (Shape::Tuple | Shape::Array, Some(_)) => true,
            _ => false,
        };
        if let (true, Some(expected)) = (mismatched, expected) {
            let found = self.product(shape, args, None, span)?;
            return Err(self.type_mismatch(span, &found, expected));
        }
        let (fields, result) = match shape {
            // Rules tup1 and tup2 (§7.4) allow an expected tuple to supply polymorphic field types.
            Shape::Tuple => {
                let Some(expected) = expected else {
                    return args
                        .iter()
                        .map(|(_, e)| self.infer(e))
                        .collect::<Result<_, _>>()
                        .map(Tuple);
                };
                let fields = match expected {
                    Tuple(fields) => fields.clone(),
                    _ => args.iter().map(|_| self.meta()).collect(),
                };
                (fields.clone(), Tuple(fields))
            }
            Shape::Array => {
                let t = self.meta();
                self.constrain(&t, Constraint::VIEW_FREE)?;
                (
                    vec![t.clone(); args.len()],
                    Array {
                        element: t.into(),
                        len: args.len(),
                    },
                )
            }
            Shape::Box => {
                let field = self.meta();
                (vec![field.clone()], Named(Name::boxed(), vec![field]))
            }
            Shape::Record(n, _) | Shape::Variant(n) => self.constructor(n),
        };
        if fields.len() != args.len() {
            let subject = match shape {
                Shape::Variant(n) | Shape::Record(n, _) => {
                    format!("`{}`", self.constructor_name(n))
                }
                _ => "this constructor".into(),
            };
            return Err(self.arity_error(
                &subject,
                count(fields.len(), "argument"),
                args.len(),
                span,
            ));
        }
        if let Some(expected) = expected.filter(|ty| **ty != result) {
            self.sub_at(&result, expected, span)?;
        }
        for (i, a) in args {
            self.check(a, &fields[*i])?;
        }
        Ok(result)
    }

    pub(super) fn field(
        &mut self,
        ty: &Ty,
        field: &str,
        x: &Expr,
        span: TextRange,
    ) -> Result<(usize, Ty), ErrorKind> {
        let ty = self.zonk(ty);
        let found = match &ty {
            Tuple(ts) => field
                .parse::<usize>()
                .ok()
                .and_then(|i| Some((i, ts.get(i)?.clone()))),
            Named(n, args) => {
                let labels = self.record_labels(n);
                labels.iter().position(|l| l == field).map(|i| {
                    let c = &self.bindings.constructors[n];
                    (i, c.fields(args)[i].clone())
                })
            }
            Meta(_) => {
                return Err(self.unknown_receiver(&format!("access field `{field}` of"), x));
            }
            _ => None,
        };
        if let Some(found) = found {
            return Ok(found);
        }
        let help = match &ty {
            Named(n, _) => similar_name(field, self.record_labels(n).iter().map(String::as_str))
                .map(|l| format!("did you mean `{l}`?").into()),
            _ => None,
        };
        let message = format!("no field `{field}` on type `{}`", self.type_text(&ty));
        Err(self.describe_error(ErrorKind::UnknownField, span, message, help))
    }

    fn pattern_type(
        &mut self,
        p: &Pattern,
        t: &Ty,
        pattern: &Ty,
        span: TextRange,
    ) -> Result<(), ErrorKind> {
        self.unify(t, pattern)
            .map_err(|kind| self.pattern_error(kind, p, t, pattern, span))
    }

    fn pattern_error(
        &mut self,
        kind: ErrorKind,
        p: &Pattern,
        t: &Ty,
        pattern: &Ty,
        span: TextRange,
    ) -> ErrorKind {
        if kind != ErrorKind::Mismatch {
            self.blame(kind, span);
            return kind;
        }
        let mut printer = self.printer();
        let expected = printer.text(t);
        let found = printer.text(pattern);
        let message =
            format!("pattern `{p}` of type `{found}` cannot match a value of type `{expected}`");
        self.describe_error(kind, span, message, None)
    }

    pub(super) fn pattern(&mut self, p: &Pattern, t: &Ty) -> Result<(), ErrorKind> {
        match p {
            Pattern::Any(n) => {
                if let Some(n) = n {
                    self.bind(n, t.clone(), hir::Binding::Immutable);
                }
            }
            Pattern::Discard(id, _) => *self.type_slot(*id) = Some(t.clone()),
            Pattern::Unit(span) => self.pattern_type(p, t, &Unit, *span)?,
            Pattern::Bool(_, span) => self.pattern_type(p, t, &Bool, *span)?,
            Pattern::Integer(n, suffix, span) => {
                let ty = suffix.map_or_else(|| self.integer(*span), Integer);
                self.pattern_type(p, t, &ty, *span)?;
                self.pattern_integers.push((ty, *n, *span));
            }
            Pattern::Product(shape, ps, span) => {
                let span = *span;
                let fields = match shape {
                    Shape::Variant(n) | Shape::Record(n, _) => {
                        let (fields, result) = self.constructor(n);
                        self.pattern_type(p, t, &result, span)?;
                        fields
                    }
                    Shape::Tuple => self.tuple_parts(self.zonk(t), ps.len()).map_err(|kind| {
                        let tuple = Tuple(ps.iter().map(|_| self.meta()).collect());
                        self.pattern_error(kind, p, t, &tuple, span)
                    })?,
                    Shape::Array => {
                        let element = self.meta();
                        self.constrain(&element, Constraint::VIEW_FREE)?;
                        let array = Array {
                            element: Box::new(element.clone()),
                            len: ps.len(),
                        };
                        self.pattern_type(p, t, &array, span)?;
                        vec![element; ps.len()]
                    }
                    Shape::Box => unreachable!(),
                };
                if ps.len() != fields.len() {
                    let (Shape::Variant(n) | Shape::Record(n, _)) = shape else {
                        unreachable!("tuple and array patterns fix their own length")
                    };
                    let message = format!(
                        "`{}` has {} but the pattern `{p}` has {}",
                        self.constructor_name(n),
                        count(fields.len(), "field"),
                        ps.len()
                    );
                    return Err(self.describe_error(ErrorKind::ArityMismatch, span, message, None));
                }
                for (p, t) in ps.iter().zip(fields) {
                    self.pattern(p, &t)?;
                }
            }
        }
        Ok(())
    }

    // With `result`, every arm is checked against it. Without it, arms are inferred and joined.
    pub(super) fn match_expr(
        &mut self,
        x: &Expr,
        arms: &[Arm],
        span: TextRange,
        result: Option<Ty>,
    ) -> Result<Ty, ErrorKind> {
        let ty = self.infer(x)?;
        let before = self.diverges;
        let mut diverges = true;
        let mut rows = Vec::new();
        let mut branches = Vec::new();
        for Arm(p, g, b) in arms {
            let scope = self.env.len();
            self.diverges = before;
            self.pattern(p, &ty)?;
            if let Some(g) = g {
                self.check(g, &Bool)?;
            } else {
                rows.push(vec![p.clone()]);
            }
            if let Some(ty) = &result {
                self.check(b, ty)?;
            } else {
                branches.push((self.infer_sigma(b)?, self.diverges, b.span));
            }
            diverges &= self.diverges;
            self.env.truncate(scope);
        }
        self.diverges = diverges;
        if let Some(w) = self.witness(&[self.zonk(&ty)], rows) {
            let mut d = module::diagnostic(ErrorKind::NonExhaustive, span);
            d.message = format!("missing pattern: {}", w[0]);
            self.error = Some(d);
            return Err(ErrorKind::NonExhaustive);
        }
        match result {
            Some(ty) => Ok(ty),
            None => self.join(branches),
        }
    }

    // Value existence depends only on whether each type argument has an inhabitant.
    // Revisiting the same application on one path cannot produce a finite value.
    fn inhabited(&self, t: &Ty, vars: &[(usize, bool)], search: &mut Inhabitance) -> bool {
        match t {
            Named(n, args) if *n == Name::boxed() => self.inhabited(&args[0], vars, search),
            Named(n, args) => {
                let args = args
                    .iter()
                    .map(|a| self.inhabited(a, vars, search))
                    .collect::<Vec<_>>();
                let key = (n.clone(), args.clone());
                if let Some(&exists) = search.known.get(&key) {
                    return exists;
                }
                if !search.active.insert(key.clone()) {
                    search.cycle_hits += 1;
                    return false;
                }
                let cycle_hits = search.cycle_hits;
                let exists = self
                    .bindings
                    .constructors
                    .values()
                    .filter(|c| &c.owner == n)
                    .any(|c| {
                        let vars = c
                            .params
                            .iter()
                            .copied()
                            .zip(args.iter().copied())
                            .collect::<Vec<_>>();
                        c.fields.iter().all(|t| self.inhabited(t, &vars, search))
                    });
                search.active.remove(&key);
                // A failed search cut short by an ancestor may succeed on another path.
                if exists || search.cycle_hits == cycle_hits {
                    search.known.insert(key, exists);
                }
                exists
            }
            All(ids, body) => {
                // A polymorphic value must exist even for empty type arguments.
                let mut vars = vars.to_vec();
                vars.extend(ids.iter().map(|&id| (id, false)));
                self.inhabited(body, &vars, search)
            }
            Rigid(id) => vars.iter().find(|(i, _)| i == id).is_none_or(|(_, v)| *v),
            Array { element, len } => *len == 0 || self.inhabited(element, vars, search),
            Tuple(ts) => ts.iter().all(|t| self.inhabited(t, vars, search)),
            _ => true,
        }
    }

    // Writes a variant pattern with its rendered payload as source writes it in this scope, or
    // `_` where no path reaches the variant.
    fn variant_text(&self, n: &Name, payload: &[String]) -> String {
        let Some(name) = self.constructor_path(n) else {
            return "_".into();
        };
        if payload.is_empty() {
            return name;
        }
        format!("{name}({})", payload.join(", "))
    }

    // A witness describes an inhabited combination of values missed by every unguarded row.
    pub(super) fn witness(&self, types: &[Ty], rows: Vec<Vec<Pattern>>) -> Option<Vec<String>> {
        let (ty, tail) = types.split_first()?;
        let is_any = |p: &Pattern| matches!(p, Pattern::Any(_) | Pattern::Discard(..));
        if rows.iter().any(|r| r.iter().all(is_any)) {
            return None;
        }
        if !rows.is_empty() && rows.iter().all(|row| is_any(&row[0])) {
            if !self.inhabited(&self.zonk(ty), &[], &mut Inhabitance::default()) {
                return None;
            }
            let tails = rows
                .into_iter()
                .map(|r| r.into_iter().skip(1).collect())
                .collect();
            let witness = self.witness(tail, tails)?;
            return Some(std::iter::once("_".into()).chain(witness).collect());
        }
        // Witness heads are synthetic, so they carry no source span.
        let none = TextRange::default();
        let wild = Pattern::Any(None);
        let mut heads = Vec::new();
        match self.zonk(ty) {
            Bool => heads.extend([false, true].map(|b| (Pattern::Bool(b, none), vec![]))),
            Unit => heads.push((Pattern::Unit(none), vec![])),
            Array { element, len }
                if rows
                    .iter()
                    .any(|row| matches!(&row[0], Pattern::Product(Shape::Array, ..))) =>
            {
                heads.push((
                    Pattern::Product(Shape::Array, vec![], none),
                    vec![*element; len],
                ))
            }
            Tuple(ts) => heads.push((Pattern::Product(Shape::Tuple, vec![], none), ts)),
            Named(n, args) if n != Name::boxed() => {
                let mut cs = self
                    .bindings
                    .constructors
                    .values()
                    .filter(|c| c.owner == n)
                    .collect::<Vec<_>>();
                cs.sort_by_key(|c| match &c.shape {
                    Shape::Variant(n) | Shape::Record(n, _) => n.text.as_str(),
                    _ => "",
                });
                for c in cs {
                    heads.push((
                        Pattern::Product(c.shape.clone(), vec![], none),
                        c.fields(&args),
                    ));
                }
            }
            t => {
                if !self.inhabited(&t, &[], &mut Inhabitance::default()) {
                    return None;
                }
                let mut ints = rows
                    .iter()
                    .filter_map(|r| match r[0] {
                        Pattern::Integer(n, ..) => Some(n),
                        _ => None,
                    })
                    .collect::<Vec<_>>();
                ints.sort_unstable();
                ints.dedup();
                if let Integer(i) = t {
                    let mut missing = *i.bounds().start();
                    for &n in &ints {
                        if n == missing {
                            missing += 1;
                        }
                    }
                    if i.bounds().contains(&missing) {
                        ints.push(missing);
                    }
                } else {
                    heads.push((wild.clone(), vec![]));
                }
                for n in ints {
                    heads.push((Pattern::Integer(n, None, none), vec![]));
                }
            }
        }
        for (head, fields) in heads {
            let count = fields.len();
            let mut next = Vec::new();
            for row in &rows {
                let mut prefix = match (&row[0], &head) {
                    (Pattern::Any(_) | Pattern::Discard(..), _) => vec![wild.clone(); count],
                    (Pattern::Product(s, ps, _), Pattern::Product(t, ..)) if s == t => ps.clone(),
                    (Pattern::Integer(a, ..), Pattern::Integer(b, ..)) if a == b => vec![],
                    (Pattern::Bool(a, _), Pattern::Bool(b, _)) if a == b => vec![],
                    (Pattern::Unit(_), Pattern::Unit(_)) => vec![],
                    _ => continue,
                };
                prefix.extend_from_slice(&row[1..]);
                next.push(prefix);
            }
            let mut ts = fields;
            ts.extend_from_slice(tail);
            let mut parts = if next.is_empty() {
                if !ts
                    .iter()
                    .all(|t| self.inhabited(t, &[], &mut Inhabitance::default()))
                {
                    continue;
                }
                vec!["_".to_owned(); ts.len()]
            } else if let Some(w) = self.witness(&ts, next) {
                w
            } else {
                continue;
            };
            let rest = parts.split_off(count);
            let value = match head {
                Pattern::Any(_) | Pattern::Discard(..) => "_".into(),
                Pattern::Unit(_) => "()".into(),
                Pattern::Bool(b, _) => b.to_string(),
                Pattern::Integer(n, ..) => n.to_string(),
                Pattern::Product(Shape::Variant(n), ..) => self.variant_text(&n, &parts),
                Pattern::Product(Shape::Tuple, ..) => format!(
                    "({}{})",
                    parts.join(", "),
                    if count == 1 { "," } else { "" }
                ),
                Pattern::Product(Shape::Array, ..) => format!("[{}]", parts.join(", ")),
                Pattern::Product(Shape::Box, ..) => unreachable!(),
                Pattern::Product(Shape::Record(n, ls), ..) => {
                    let s = ls.iter().zip(parts).map(|(l, p)| format!("{l}: {p}"));
                    let n = self.constructor_name(&n);
                    format!("{n} {{ {} }}", s.collect::<Vec<_>>().join(", "))
                }
            };
            return Some(std::iter::once(value).chain(rest).collect());
        }
        None
    }
}
