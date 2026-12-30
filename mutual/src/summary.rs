//! Function summaries computed bottom-up over the call graph (step 5a: `ret`).
//!
//! A summary records, for each view slot of a private function's result, the parameter places
//! the view may point to. A caller of a statically known private callee then keeps result loans
//! only on the matching argument places instead of on every argument view slot, so extracting a
//! returned view into a function keeps the verdict of the inlined code (spec §3-§5).
//!
//! ```text
//! fn title(d: &D) -> &u32 { &d.header.title }   // ret: result <- (*d).header.title
//! t = title(&d)      // loans d.header.title only
//! d.body.n := 1      // accepted, as when `&d.header.title` is written inline
//! ```
//!
//! # Order of checking
//!
//! [`check`] takes one declaration group, builds its call graph over private callees in the
//! group, splits it into strongly connected components with [`components`], and checks the
//! components callee first, so every call sees a finished callee summary. A component with
//! recursion starts its members from [`Summary::bottom`] and rechecks a member whenever the
//! summary of one of its callees in the component grows, until nothing changes.
//!
//! Public functions get [`Entry::Public`] and are judged by their signature; calls through
//! function values and builtins never consult a summary. Neither takes part in the fixpoint.
//!
//! # Termination and early rejection
//!
//! Summaries only grow, and origin paths after the last dereference are bounded by the
//! parameter types (views cannot point into `Box` or enum payloads yet), so the fixpoint
//! terminates. Spec §5 condition 1 path widening is not implemented and becomes necessary once
//! such views exist. A member rejected before the fixpoint is reached stays rejected, because a
//! smaller summary only removes result loans and so never removes an error.
use crate::borrow::{Loan, Origins};
use crate::cfg::{self, Graph, Id, Input, Operand, Place, Projection, Rhs};
use crate::{ownership, Diagnostic};
use infer::{hir::Function, Checked};
use std::collections::{BTreeMap, BTreeSet, VecDeque};

/// A place a returned view may point to, in the callee's parameter coordinates.
///
/// The caller rebuilds the place as `argument ++ slot ++ [Deref] ++ path`.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) struct Origin {
    /// A view slot of a parameter: the parameter local and the path to the view.
    /// It may lie behind a dereference, as in a view stored in a borrowed tuple.
    pub slot: Place,
    /// Field and index projections after dereferencing the slot.
    pub path: Vec<Projection>,
    /// The view may point to an unknown projection of the path.
    pub opaque: bool,
}

impl Origin {
    /// The caller place this origin names, `argument ++ slot ++ [Deref] ++ path`, or `None`
    /// when the argument is not a place. Parameter locals are numbered like the call operands.
    pub fn in_caller(&self, args: &[Operand]) -> Option<Place> {
        let arg = crate::borrow::place(args.get(self.slot.0 as usize)?)?;
        let mut p = arg.clone();
        p.1.extend(&self.slot.1);
        p.1.push(Projection::Deref);
        p.1.extend(&self.path);
        Some(p)
    }
}

/// Converts a loan that reaches the callee's result into an origin, or `None` when its target is
/// not behind a parameter view (the caller then treats the summary as unknown).
fn origin(g: &Graph, loan: &Loan) -> Option<Origin> {
    let target = &loan.target;
    if target.0 >= g.result {
        return None;
    }
    let mut slot = target.canonical();
    let i = slot.1.iter().rposition(|p| *p == Projection::Deref)?;
    let path = slot.1.split_off(i + 1);
    slot.1.pop();
    Some(Origin {
        slot,
        path,
        opaque: loan.opaque,
    })
}

type Ret = BTreeMap<Vec<Projection>, BTreeSet<Origin>>;

/// What callers may assume about one private function.
///
/// Summaries form a join semilattice ordered by inclusion: [`Summary::bottom`] says the result
/// points nowhere (no returning path seen yet), and the top element says nothing is known, which
/// callers treat like a public function. Later summaries (`use`, `flow`, `init`) are meant to be
/// added as fields and joined in the same fixpoint.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Summary {
    /// Origins by result slot. Missing slots have no origin; None denotes unknown origins.
    ret: Option<Ret>,
}

impl Summary {
    /// The starting point of a recursive component: no origins for any result slot.
    pub fn bottom() -> Self {
        Self {
            ret: Some(Ret::new()),
        }
    }

    fn top() -> Self {
        Self { ret: None }
    }

    /// Builds the summary of a checked function from the loans held by its result `slots` at
    /// every `Return`. A loan without a parameter origin makes the whole summary unknown.
    pub fn from_returns<'a>(
        g: &Graph,
        slots: impl Iterator<Item = &'a Place>,
        results: &Origins,
    ) -> Self {
        let mut ret = Ret::new();
        for slot in slots {
            let Some(loans) = results.get(slot) else {
                continue;
            };
            let Some(origins) = loans.iter().map(|loan| origin(g, loan)).collect() else {
                return Self::top();
            };
            ret.insert(slot.1.clone(), origins);
        }
        Self { ret: Some(ret) }
    }

    /// Origins of the result slot at `slot` (its path from the result local), or `None` when the
    /// summary is unknown. An empty iterator means the call never returns a view there.
    pub fn origins(&self, slot: &[Projection]) -> Option<impl Iterator<Item = &Origin>> {
        Some(self.ret.as_ref()?.get(slot).into_iter().flatten())
    }

    /// Adds `other` to `self` and reports whether `self` grew.
    fn join(&mut self, other: Self) -> bool {
        let Some(ret) = &mut self.ret else {
            return false;
        };
        let Some(new) = other.ret else {
            self.ret = None;
            return true;
        };
        let mut changed = false;
        for (slot, origins) in new {
            let entry = ret.entry(slot).or_default();
            let len = entry.len();
            entry.extend(origins);
            changed |= entry.len() != len;
        }
        changed
    }
}

/// The summary state of one function.
#[derive(Clone)]
pub(crate) enum Entry {
    /// A `pub` function: callers use its signature.
    Public,
    /// A private function of the group being checked whose component has not been reached.
    Pending,
    /// A private function with its current (or, after [`check`], final) summary.
    Private(Summary),
}

/// Summary states indexed by function number, in the numbering shared with type checking and
/// the VM. A REPL session keeps one table across submissions.
#[derive(Clone, Default)]
pub(crate) struct Summaries(Vec<Entry>);

impl Summaries {
    /// Number of functions with an entry.
    pub fn len(&self) -> usize {
        self.0.len()
    }

    /// The entry of `function`.
    ///
    /// # Panics
    ///
    /// Panics if `function` has no entry, i.e. it was not part of an accepted group.
    pub fn get(&self, function: Id) -> &Entry {
        &self.0[function as usize]
    }
}

/// Collects the statically known callees of `g`, including calls inside closure bodies.
fn callees(g: &Graph, found: &mut BTreeSet<usize>) {
    for block in &g.blocks {
        for (action, _) in &block.steps {
            match action {
                cfg::Action::Assign {
                    rhs: Rhs::Call(Operand(Input::Function(f), _), _),
                    ..
                } => _ = found.insert(*f as usize),
                cfg::Action::Assign {
                    rhs: Rhs::Closure(body, _),
                    ..
                } => callees(body, found),
                _ => {}
            }
        }
    }
}

/// Splits a graph into strongly connected components (Tarjan's algorithm).
///
/// `edges[v]` lists the callees of vertex `v`. Returns every vertex exactly once, grouped into
/// components sorted by vertex, with each component after all components it calls into, so
/// processing them in order handles callees first. A component does not say whether it is
/// recursive; a single vertex may or may not have a self edge.
///
/// Runs in `O(V + E)` plus sorting each component, with an explicit frame stack instead of native
/// recursion, so a call chain of any length cannot overflow the stack.
fn components(edges: &[Vec<usize>]) -> Vec<Vec<usize>> {
    let n = edges.len();
    let mut index = vec![None; n];
    let mut low = vec![0; n];
    let mut on_stack = vec![false; n];
    let mut stack = Vec::new();
    let mut components = Vec::new();
    let mut visited = 0;
    for root in 0..n {
        if index[root].is_some() {
            continue;
        }
        // Each frame is a vertex and the position of its next edge.
        let mut frames = vec![(root, 0)];
        while let Some(&mut (v, ref mut next)) = frames.last_mut() {
            if *next == 0 && index[v].is_none() {
                index[v] = Some(visited);
                low[v] = visited;
                visited += 1;
                stack.push(v);
                on_stack[v] = true;
            }
            if let Some(&w) = edges[v].get(*next) {
                *next += 1;
                match index[w] {
                    None => frames.push((w, 0)),
                    Some(i) if on_stack[w] => low[v] = low[v].min(i),
                    Some(_) => {}
                }
                continue;
            }
            frames.pop();
            if let Some(&(parent, _)) = frames.last() {
                low[parent] = low[parent].min(low[v]);
            }
            if Some(low[v]) != index[v] {
                continue;
            }
            let mut component = Vec::new();
            while let Some(w) = stack.pop() {
                on_stack[w] = false;
                component.push(w);
                if w == v {
                    break;
                }
            }
            component.sort_unstable();
            components.push(component);
        }
    }
    components
}

/// The functions of one declaration group, lowered once and shared by all components.
struct Group<'a> {
    types: &'a Checked,
    graphs: Vec<Graph>,
    offset: usize,
}

impl Group<'_> {
    /// Checks one component and stores its members' summaries in `next`.
    ///
    /// Members start from [`Summary::bottom`] and are checked from a work queue. When a member's
    /// summary grows, its callers inside the component are queued again, so the last check of
    /// every member sees the final summaries and doubles as its diagnostic check. A component
    /// without recursion is checked once.
    ///
    /// # Errors
    ///
    /// Returns the first rejected member (its index in the group) and its diagnostic. `next` may
    /// then hold partial summaries; [`check`] discards it.
    fn component(
        &self,
        next: &mut Summaries,
        edges: &[Vec<usize>],
        component: &[usize],
    ) -> Result<(), (usize, Diagnostic)> {
        for &f in component {
            let entry = &mut next.0[self.offset + f];
            if matches!(entry, Entry::Pending) {
                *entry = Entry::Private(Summary::bottom());
            }
        }
        let mut callers: BTreeMap<usize, Vec<usize>> = BTreeMap::new();
        for &f in component {
            for &callee in edges[f].iter().filter(|c| component.contains(c)) {
                callers.entry(callee).or_default().push(f);
            }
        }
        // Paths after the last deref are type-bounded: views cannot point into Box or enum
        // payloads yet. Spec §5 condition 1 path widening is not implemented.
        let mut queue: VecDeque<usize> = component.iter().copied().collect();
        let mut queued: BTreeSet<usize> = component.iter().copied().collect();
        while let Some(f) = queue.pop_front() {
            queued.remove(&f);
            // Early rejection is monotone: fewer result loans never add errors.
            let outcome = ownership::check(self.types, next, &self.graphs[f], Default::default())
                .map_err(|e| (f, e))?;
            let Entry::Private(summary) = &mut next.0[self.offset + f] else {
                continue;
            };
            if !summary.join(outcome.summary) {
                continue;
            }
            for &caller in callers.get(&f).into_iter().flatten() {
                if queued.insert(caller) {
                    queue.push_back(caller);
                }
            }
        }
        Ok(())
    }
}

/// Checks the ownership of a declaration group and appends its summaries.
///
/// `functions` are numbered after the functions already in `summaries`. Every function is
/// checked once its private callees in the group have final summaries (see the module docs).
///
/// # Errors
///
/// Returns one diagnostic when any function is rejected, and leaves `summaries` unchanged, so a
/// failed REPL submission keeps the previous table. Components that call a rejected component are
/// skipped, and the reported error is the first in declaration order among the functions that
/// were checked, so a callee's error is reported before its caller's even if the caller is
/// declared first. Inside a recursive component the first member rejected in work-queue order is
/// reported, possibly from a round before the fixpoint: the verdict is the same, but the
/// diagnostic may point at a later statement than the conflict the final summaries would show.
pub(crate) fn check(
    types: &Checked,
    functions: &[Function],
    summaries: &mut Summaries,
) -> Result<(), Diagnostic> {
    let offset = summaries.0.len();
    let group = Group {
        types,
        graphs: functions.iter().map(|f| cfg::function(types, f)).collect(),
        offset,
    };
    // Only private callees in this group need a summary before their callers are checked.
    let edges: Vec<Vec<usize>> = group
        .graphs
        .iter()
        .map(|g| {
            let mut found = BTreeSet::new();
            callees(g, &mut found);
            found
                .into_iter()
                .filter_map(|f| f.checked_sub(offset))
                .filter(|&f| !functions[f].public)
                .collect()
        })
        .collect();
    let mut next = summaries.clone();
    next.0.extend(functions.iter().map(|f| {
        if f.public {
            Entry::Public
        } else {
            Entry::Pending
        }
    }));
    let mut failed = vec![false; functions.len()];
    let mut errors = Vec::new();
    for component in components(&edges) {
        let blocked = component
            .iter()
            .flat_map(|&f| &edges[f])
            .any(|&callee| failed[callee]);
        let result = if blocked {
            Err(None)
        } else {
            group.component(&mut next, &edges, &component).map_err(Some)
        };
        if let Err(error) = result {
            errors.extend(error);
            for &f in &component {
                failed[f] = true;
            }
        }
    }
    if let Some((_, e)) = errors.into_iter().min_by_key(|(f, _)| *f) {
        return Err(e);
    }
    *summaries = next;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::components;

    #[test]
    fn components_are_callee_first_and_survive_long_chains() {
        // 0 -> 1 -> 2 -> 1, 3 isolated.
        assert_eq!(
            components(&[vec![1], vec![2], vec![1], vec![]]),
            [vec![1, 2], vec![0], vec![3]]
        );
        let n = 200_000;
        let chain: Vec<Vec<usize>> = (0..n).map(|i| (i + 1..n).take(1).collect()).collect();
        let found = components(&chain);
        assert_eq!(found.len(), n);
        assert_eq!(found[0], [n - 1]);
    }
}
