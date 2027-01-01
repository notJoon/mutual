//! Type rendering and wording helpers shared by diagnostics.
use super::*;

/// A type variable occurrence that needs a printed name.
#[derive(Clone, Copy, PartialEq, Eq, Hash)]
enum Var {
    Bound(usize),
    Skolem(usize),
    Meta(usize),
}

/// Renders the types of one diagnostic with a shared name table, so distinct variables never
/// print alike. Declared binder names are kept, and a clash appends a number (`b`, `b1`).
pub(crate) struct Printer<'a> {
    cx: &'a Infer,
    names: HashMap<Var, String>,
    // Unconstrained metas print as `_` unless the diagnostic needs to relate them.
    name_metas: bool,
    // Prelude types printed as `prelude::T` because a declaration of the same name also appears.
    qualified: Vec<String>,
}

impl Infer {
    pub(crate) fn printer(&self) -> Printer<'_> {
        Printer {
            cx: self,
            names: HashMap::new(),
            name_metas: false,
            qualified: Vec::new(),
        }
    }

    pub(crate) fn type_text(&self, ty: &Ty) -> String {
        self.printer().text(ty)
    }

    pub(crate) fn meta_constraint(&self, id: usize) -> Constraint {
        id.checked_sub(self.first_id)
            .and_then(|i| self.constraints.get(i))
            .copied()
            .unwrap_or(Constraint::ANY)
    }
}

impl Printer<'_> {
    pub(crate) fn naming_metas(mut self) -> Self {
        self.name_metas = true;
        self
    }

    /// Qualifies a prelude type as `prelude::T` wherever a declaration named `T` also occurs in
    /// `types`, so the types of one diagnostic never print alike.
    pub(crate) fn distinguishing(mut self, types: &[&Ty]) -> Self {
        let mut names = Vec::new();
        for ty in types {
            self.cx.zonk(ty).any(&mut |t| {
                if let Named(n, _) = t {
                    names.push(n.clone());
                }
                false
            });
        }
        self.qualified = names
            .iter()
            .filter(|n| hir::is_internal(n) && names.iter().any(|m| m == hir::source_name(n)))
            .cloned()
            .collect();
        self
    }

    pub(crate) fn text(&mut self, ty: &Ty) -> String {
        let ty = self.cx.zonk(ty);
        self.render(&ty, 0)
    }

    fn name(&mut self, var: Var, base: &str) -> String {
        if let Some(name) = self.names.get(&var) {
            return name.clone();
        }
        let mut name = base.to_owned();
        let mut suffix = 1;
        while self.names.values().any(|taken| *taken == name) {
            name = format!("{base}{suffix}");
            suffix += 1;
        }
        self.names.insert(var, name.clone());
        name
    }

    fn binder(&mut self, var: Var, binder: usize) -> String {
        let cx = self.cx;
        self.name(var, &cx.bindings.names[binder])
    }

    fn list(&mut self, items: &[Ty]) -> String {
        items
            .iter()
            .map(|t| self.render(t, 0))
            .collect::<Vec<_>>()
            .join(", ")
    }

    fn tuple(&mut self, items: &[Ty]) -> String {
        let text = self.list(items);
        if items.len() == 1 {
            return format!("({text},)");
        }
        format!("({text})")
    }

    fn render(&mut self, t: &Ty, prec: u8) -> String {
        let (s, p) = match t {
            Ref(m, t) => {
                let mode = if *m == Mode::Mut { "mut " } else { "" };
                (format!("&{mode}{}", self.render(t, 2)), 3)
            }
            Integer(name) => (name.name().into(), 3),
            Unit => ("()".into(), 3),
            Bool => ("bool".into(), 3),
            Meta(id) => {
                let text = match self.cx.meta_constraint(*id).numeric {
                    Numeric::Integer => "{integer}".into(),
                    Numeric::Comparable => "{comparable}".into(),
                    Numeric::None if self.name_metas => {
                        let count = self
                            .names
                            .keys()
                            .filter(|v| matches!(v, Var::Meta(_)))
                            .count();
                        self.name(Var::Meta(*id), &format!("?{}", count + 1))
                    }
                    Numeric::None => "_".into(),
                };
                (text, 3)
            }
            Rigid(i) => (self.binder(Var::Bound(*i), *i), 3),
            Skolem { fresh, binder } => (self.binder(Var::Skolem(*fresh), *binder), 3),
            Named(n, items) => {
                let source = hir::source_name(n);
                let mut name = if self.qualified.contains(n) {
                    format!("prelude::{source}")
                } else {
                    source.to_owned()
                };
                if !items.is_empty() {
                    name.push('<');
                    name.push_str(&self.list(items));
                    name.push('>');
                }
                (name, 3)
            }
            Array { element, len } => (format!("[{}; {len}]", self.render(element, 0)), 3),
            Tuple(items) => (self.tuple(items), 3),
            Arr(args, b) => {
                let domain = match args.as_slice() {
                    [arg @ (Tuple(_) | Unit)] => format!("({})", self.render(arg, 2)),
                    [arg] => self.render(arg, 2),
                    args => self.tuple(args),
                };
                (format!("{domain} -> {}", self.render(b, 1)), 1)
            }
            All(ids, b) => {
                // Binders are named in order of first use in the body, then unused ones.
                let mut order = Vec::new();
                b.any(&mut |x| {
                    if let Rigid(i) = x {
                        if ids.contains(i) && !order.contains(i) {
                            order.push(*i)
                        }
                    }
                    false
                });
                order.extend(
                    ids.iter()
                        .filter(|i| !order.contains(i))
                        .collect::<Vec<_>>(),
                );
                let binders = order
                    .iter()
                    .map(|&i| {
                        let name = self.binder(Var::Bound(i), i);
                        if self.cx.bindings.parameters[i].numeric == Numeric::Comparable {
                            return format!("{name}: Ord");
                        }
                        name
                    })
                    .collect::<Vec<_>>()
                    .join(", ");
                (format!("for<{binders}> {}", self.render(b, 0)), 0)
            }
        };
        if p < prec {
            return format!("({s})");
        }
        s
    }
}

/// Returns the candidate closest to `name` when it is within a small edit distance, for
/// "did you mean" suggestions. A candidate that shares no character position is never suggested.
pub fn similar_name<'a>(
    name: &str,
    candidates: impl IntoIterator<Item = &'a str>,
) -> Option<&'a str> {
    let limit = (name.chars().count() / 3).max(1);
    candidates
        .into_iter()
        .filter(|c| *c != name)
        .map(|c| (edit_distance(name, c), c))
        .filter(|&(d, c)| d <= limit && d < name.chars().count().max(c.chars().count()))
        .min_by_key(|&(d, c)| (d, c))
        .map(|(_, c)| c)
}

fn edit_distance(a: &str, b: &str) -> usize {
    let b: Vec<char> = b.chars().collect();
    let mut row: Vec<usize> = (0..=b.len()).collect();
    for (i, x) in a.chars().enumerate() {
        let mut diagonal = row[0];
        row[0] = i + 1;
        for (j, y) in b.iter().enumerate() {
            let substitute = diagonal + usize::from(x != *y);
            diagonal = row[j + 1];
            row[j + 1] = substitute.min(row[j] + 1).min(diagonal + 1);
        }
    }
    row[b.len()]
}

/// Formats a count with its noun, such as `1 argument` or `2 arguments`.
pub(crate) fn count(n: usize, noun: &str) -> String {
    if n == 1 {
        return format!("1 {noun}");
    }
    format!("{n} {noun}s")
}

/// Chooses the verb agreeing with a count.
pub(crate) fn was(n: usize) -> &'static str {
    if n == 1 {
        "was"
    } else {
        "were"
    }
}
