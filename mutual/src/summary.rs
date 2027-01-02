//! Function summaries computed bottom-up over the call graph (`ret` and `use`).
//!
//! For each private function, a summary records:
//! - `ret`: for each view slot of the result, the parameter places the view may point to.
//! - `use`: for each view slot of the parameters, the relative paths read (`Shared`) or
//!   written/moved (`Mut`) by the body.
//!
//! A caller of a statically known private callee borrows only the callee's `use` footprint during
//! the call, requires initialization only on paths overlapping `use` or `ret`, and forms result
//! views only at the `ret` origins, keeping the verdict of the inlined code (spec §3-§5).
//!
//! ```text
//! fn title(d: &D) -> &u32 { &d.header.title }   // use: {}, ret: result <- (*d).header.title
//! t = title(&d)      // forms and loans d.header.title only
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
//! Summaries only grow, and paths after the last dereference are bounded by the parameter types
//! (views cannot point into `Box` or enum payloads yet), so the fixpoint terminates. Spec §5
//! condition 1 path widening is not implemented and becomes necessary once such views exist. A
//! member rejected before the fixpoint is reached stays rejected, because a smaller summary only
//! imposes fewer call borrows, initialization checks, and result loans, and so never removes an
//! error.
use crate::borrow::{Loan, Origins};
use crate::cfg::{self, Graph, Id, Input, Operand, Place, Projection, Rhs};
use crate::{ownership, Diagnostic};
use infer::{hir::Function, Checked, Mode};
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

/// Splits a resolved target behind a parameter view into its canonical slot and relative path.
pub(crate) fn param_target(g: &Graph, target: &Place) -> Option<(Place, Vec<Projection>)> {
    if target.0 >= g.result || g.locals[target.0 as usize].saved {
        return None;
    }
    let mut slot = target.canonical();
    let i = slot.1.iter().rposition(|p| *p == Projection::Deref)?;
    let path = slot.1.split_off(i + 1);
    slot.1.pop();
    Some((slot, path))
}

/// Converts a loan that reaches the callee's result into an origin, or `None` when its target is
/// not behind a parameter view (the caller then treats the summary as unknown).
fn origin(g: &Graph, loan: &Loan) -> Option<Origin> {
    let (slot, path) = param_target(g, &loan.target)?;
    Some(Origin {
        slot,
        path,
        opaque: loan.opaque,
    })
}

type Ret = BTreeMap<Vec<Projection>, BTreeSet<Origin>>;

/// Access mode recorded in a `use` footprint (`Read < Write`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) enum UseMode {
    Read,
    Write,
}

impl UseMode {
    pub fn mode(self) -> Mode {
        match self {
            Self::Read => Mode::Shared,
            Self::Write => Mode::Mut,
        }
    }
}

/// Normalized relative paths and their strongest access modes behind one view slot.
pub(crate) type Extent = BTreeMap<Vec<Projection>, UseMode>;
/// Access extents indexed by canonical parameter view slot.
pub(crate) type Uses = BTreeMap<Place, Extent>;

/// Inserts `(path, mode)` into a normalized extent and reports whether the normal form grew.
fn record_path(extent: &mut Extent, path: Vec<Projection>, mode: UseMode) -> bool {
    if extent
        .iter()
        .any(|(anc, m)| path.starts_with(anc) && mode <= *m)
    {
        return false;
    }
    extent.retain(|desc, m| !(desc.len() > path.len() && desc.starts_with(&path) && *m <= mode));
    extent.insert(path, mode);
    true
}

/// Records one parameter-relative access in normal form.
pub(crate) fn record_use(uses: &mut Uses, slot: Place, path: Vec<Projection>, mode: UseMode) {
    record_path(uses.entry(slot).or_default(), path, mode);
}

/// What callers may assume about one private function.
///
/// Summaries form a join semilattice: [`Summary::bottom`] has empty `ret` and `use`, and the top
/// element says nothing is known, which callers treat like a public function. Later summaries
/// (`flow`, `init`) are meant to be added as fields and joined in the same fixpoint.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Summary {
    /// Origins by result slot. Missing slots have no origin; None denotes unknown origins.
    ret: Option<Ret>,
    /// Accessed paths and modes by parameter view slot; None denotes unknown footprint.
    uses: Option<Uses>,
}

impl Summary {
    /// The starting point of a recursive component: no origins and an empty footprint.
    pub fn bottom() -> Self {
        Self {
            ret: Some(Ret::new()),
            uses: Some(Uses::new()),
        }
    }

    fn top() -> Self {
        Self {
            ret: None,
            uses: None,
        }
    }

    /// Builds the summary of a checked function from the loans held by its result `slots` at
    /// every `Return` and the parameter accesses `uses` accumulated across its body. A loan
    /// without a parameter origin makes the whole summary unknown.
    pub fn new<'a>(
        g: &Graph,
        slots: impl Iterator<Item = &'a Place>,
        results: &Origins,
        uses: Uses,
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
        Self {
            ret: Some(ret),
            uses: Some(uses),
        }
    }

    /// Origins of the result slot at `slot` (its path from the result local), or `None` when the
    /// summary is unknown. An empty iterator means the call never returns a view there.
    pub fn origins(&self, slot: &[Projection]) -> Option<impl Iterator<Item = &Origin>> {
        Some(self.ret.as_ref()?.get(slot).into_iter().flatten())
    }

    /// Parameter view footprints, or `None` when the footprint is unknown.
    pub fn uses(&self) -> Option<&Uses> {
        self.uses.as_ref()
    }

    fn touched_by_param(
        &self,
        param: Id,
    ) -> Option<impl Iterator<Item = (&[Projection], &[Projection])>> {
        let uses = self.uses.as_ref()?;
        let ret = self.ret.as_ref()?;
        let from_uses = uses
            .iter()
            .filter(move |(slot, _)| slot.0 == param)
            .flat_map(|(slot, extent)| {
                extent
                    .keys()
                    .map(move |path| (slot.1.as_slice(), path.as_slice()))
            });
        let from_ret = ret
            .values()
            .flatten()
            .filter(move |origin| origin.slot.0 == param)
            .map(|origin| (origin.slot.1.as_slice(), origin.path.as_slice()));
        Some(from_uses.chain(from_ret))
    }

    /// Adds `other` to `self` and reports whether `self` grew.
    fn join(&mut self, other: Self) -> bool {
        let mut changed = match (&mut self.ret, other.ret) {
            (None, _) => false,
            (this @ Some(_), None) => {
                *this = None;
                true
            }
            (Some(ret), Some(new)) => {
                let mut grew = false;
                for (slot, origins) in new {
                    let entry = ret.entry(slot).or_default();
                    let len = entry.len();
                    entry.extend(origins);
                    grew |= entry.len() != len;
                }
                grew
            }
        };
        changed |= match (&mut self.uses, other.uses) {
            (None, _) => false,
            (this @ Some(_), None) => {
                *this = None;
                true
            }
            (Some(uses), Some(new)) => {
                let mut grew = false;
                for (slot, extent) in new {
                    let entry = uses.entry(slot).or_default();
                    for (path, mode) in extent {
                        grew |= record_path(entry, path, mode);
                    }
                }
                grew
            }
        };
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

    /// The summary of `function` when it is a private function, or `None` for a public function.
    pub fn private(&self, function: Id) -> Option<&Summary> {
        match self.get(function) {
            Entry::Private(summary) => Some(summary),
            Entry::Public => None,
            Entry::Pending => {
                debug_assert!(false, "callee {function} checked before its summary");
                None
            }
        }
    }

    /// Caller places behind `p` that forming `Borrow(_, p)` into `dst` requires to be
    /// initialized (`use` footprint ∪ `ret` origins), or `None` when `dst` must borrow all of `p`.
    pub fn borrow_init_places(&self, g: &Graph, dst: &Place, p: &Place) -> Option<Vec<Place>> {
        if !dst.1.is_empty() {
            return None;
        }
        let (callee, param) = g.locals[dst.0 as usize].argument?;
        let summary = self.private(callee)?;
        let mut places = Vec::new();
        for (slot_proj, path) in summary.touched_by_param(param)? {
            let mut q = p.clone();
            if let Some((first, rest)) = slot_proj.split_first() {
                debug_assert_eq!(*first, Projection::Deref);
                q.1.extend_from_slice(rest);
                q.1.push(Projection::Deref);
            }
            q.1.extend_from_slice(path);
            places.push(q);
        }
        Some(places)
    }

    /// Caller places behind the view slots of call operand `p` at `param` (`use` footprint ∪
    /// `ret` origins), or `None` when the callee has no known summary.
    pub fn operand_init_places(
        &self,
        callee: &Operand,
        param: Id,
        p: &Place,
    ) -> Option<Vec<Place>> {
        let Input::Function(id) = callee.0 else {
            return None;
        };
        let summary = self.private(id)?;
        let mut places = Vec::new();
        for (slot_proj, path) in summary.touched_by_param(param)? {
            let mut q = p.clone();
            q.1.extend_from_slice(slot_proj);
            q.1.push(Projection::Deref);
            q.1.extend_from_slice(path);
            places.push(q);
        }
        Some(places)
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
            // Early rejection is monotone: fewer call borrows and result loans never add errors.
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
