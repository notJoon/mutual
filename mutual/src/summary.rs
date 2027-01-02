//! Function summaries computed bottom-up over the call graph (`ret` and `use`).
//!
//! For each private function, a summary records:
//! - `ret`: for each view slot of the result, the parameter places the view may point to.
//! - `use`: for each view slot of the parameters, the paths behind it that the body reads
//!   (`Read`) or writes and moves (`Write`), in normal form: a path whose ancestor has at least
//!   its mode is dropped.
//!
//! A caller of a statically known private callee borrows only the callee's `use` footprint during
//! the call, requires initialization only on paths overlapping `use` or `ret`, and forms result
//! views only at the `ret` origins, keeping the verdict of the inlined code (spec §3-§5).
//!
//! ```text
//! fn title(d: &D) -> &u32 { &d.header.title }   // use: {}, ret: result <- (*d).header.title
//! fn bump(l: &mut L) { l.pos := l.pos + 1 }      // use: (*l).pos: Write
//! t = title(&d)      // forms and loans d.header.title only
//! d.body.n := 1      // accepted, as when `&d.header.title` is written inline
//! w = &lx.buf[0]
//! bump(&mut lx)      // borrows lx.pos exclusively; the buffer view stays valid
//! ```
//!
//! # Recording `use`
//!
//! The loan checker records every access at the places it resolves to through the current
//! loans, so an access through a reborrow counts at the place it reaches, a call in the body
//! contributes its callee's footprint at the argument places, and a path that ends in a panic
//! counts like any other. Only places behind a parameter view are kept, split by
//! [`param_target`] into the view slot and the path after its dereference. Reads record `Read`;
//! stores, moves, and writes record `Write`. Forming a view, copying a view, and returning one
//! are not accesses. Following a view stored behind a parameter to its referent records the
//! stored slot in the mode of the access, as the conflict rule treats a write through a stored
//! view as a write of its slot.
//!
//! # Caller places of a call
//!
//! [`Known::places`] names the caller places a call may reach behind one argument: its `use`
//! paths with their modes and its `ret` origins. It is the only translation from the callee's
//! parameter coordinates to the caller's. The loan checker asks it when an argument view is
//! formed, to borrow the `use` places and resolve them to the storage the loan covers, when the
//! call accesses its footprint, and once every argument has been evaluated, resolving each place
//! through the argument's loans to the storage it names and checking that storage against the
//! owner moves recorded for the call and against the holes.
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
use crate::cfg::{self, Argument, Graph, Id, Input, Operand, Place, Projection, Rhs};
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
        Some(caller_place(arg, &self.slot.1, &self.path, false))
    }
}

/// How a call reaches a caller place behind one argument.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Reach {
    /// The callee reads or writes the place.
    Use(UseMode),
    /// The callee may return a view of the place.
    Ret,
}

/// The caller place `base ++ slot ++ [Deref] ++ path` of a callee place behind the parameter
/// view slot `slot`. `base` is the operand passed for the parameter, or with `referent` the place
/// the argument view borrows, which already stands for the slot's leading dereference.
fn caller_place(base: &Place, slot: &[Projection], path: &[Projection], referent: bool) -> Place {
    debug_assert!(!referent || slot.first().is_none_or(|p| *p == Projection::Deref));
    let mut place = base.clone();
    let rest = slot.iter().chain([&Projection::Deref]).chain(path);
    place.1.extend(rest.skip(usize::from(referent)));
    place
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

/// What callers may assume about a private function whose summary is known.
///
/// Later summaries (`flow`, `init`) are meant to be added here and joined in the same fixpoint.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) struct Known {
    /// Origins by result slot. Missing slots have no origin.
    ret: Ret,
    /// Accessed paths and modes by parameter view slot, in normal form. Missing slots are never
    /// accessed.
    uses: Uses,
}

impl Known {
    /// Origins of the result slot at `slot` (its path from the result local). An empty iterator
    /// means the call never returns a view there.
    pub fn origins(&self, slot: &[Projection]) -> impl Iterator<Item = &Origin> {
        self.ret.get(slot).into_iter().flatten()
    }

    /// Caller places behind the view slots of parameter `param` that the call reads or writes
    /// (`use`, with the mode) or may return a view of (`ret`). `base` is the operand passed for
    /// the parameter, or with `referent` the place the argument view borrows, so each place is
    /// `base ++ slot ++ [Deref] ++ path` with the slot's leading dereference dropped for a
    /// referent. Every translation of the summary into caller places goes through here: the
    /// argument loan's footprint, the call's accesses, and its entry check.
    pub fn places(&self, param: Id, base: &Place, referent: bool) -> Vec<(Place, Reach)> {
        let used = self
            .uses
            .iter()
            .filter(|(slot, _)| slot.0 == param)
            .flat_map(|(slot, extent)| {
                extent
                    .iter()
                    .map(move |(path, mode)| (&slot.1, path, Reach::Use(*mode)))
            });
        let returned = self
            .ret
            .values()
            .flatten()
            .filter(|origin| origin.slot.0 == param)
            .map(|origin| (&origin.slot.1, &origin.path, Reach::Ret));
        used.chain(returned)
            .map(|(slot, path, reach)| (caller_place(base, slot, path, referent), reach))
            .collect()
    }

    /// Adds `other` to `self` and reports whether the normal form of `self` grew.
    fn join(&mut self, other: Self) -> bool {
        let mut grew = false;
        for (slot, origins) in other.ret {
            let entry = self.ret.entry(slot).or_default();
            let len = entry.len();
            entry.extend(origins);
            grew |= entry.len() != len;
        }
        for (slot, extent) in other.uses {
            let entry = self.uses.entry(slot).or_default();
            for (path, mode) in extent {
                grew |= record_path(entry, path, mode);
            }
        }
        grew
    }
}

/// What callers may assume about one private function.
///
/// Summaries form a join semilattice: [`Summary::bottom`] knows an empty `ret` and `use`, and
/// the top element (`None`) says nothing is known, which callers treat like a public function.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Summary(Option<Known>);

impl Summary {
    /// The starting point of a recursive component: no origins and an empty footprint.
    pub fn bottom() -> Self {
        Self(Some(Known::default()))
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
                return Self(None);
            };
            ret.insert(slot.1.clone(), origins);
        }
        Self(Some(Known { ret, uses }))
    }

    /// Adds `other` to `self` and reports whether `self` grew.
    fn join(&mut self, other: Self) -> bool {
        let Some(known) = &mut self.0 else {
            return false;
        };
        let Some(new) = other.0 else {
            self.0 = None;
            return true;
        };
        known.join(new)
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

    /// The known summary of a call to `callee`, or `None` when the call borrows whole arguments
    /// and its result may point into any of them: a public callee or an unknown summary.
    pub fn known(&self, callee: Id) -> Option<&Known> {
        match self.get(callee) {
            Entry::Private(Summary(known)) => known.as_ref(),
            Entry::Public => None,
            Entry::Pending => {
                debug_assert!(false, "callee {callee} checked before its summary");
                None
            }
        }
    }

    /// The known callee summary and parameter of the argument view local `view` of `g`, or
    /// `None` when the local is no argument view or its call borrows whole arguments.
    pub fn argument(&self, g: &Graph, view: &Place) -> Option<(&Known, Id)> {
        let Argument { callee, slot } = g.locals[view.0 as usize]
            .argument
            .filter(|_| view.1.is_empty())?;
        Some((self.known(callee)?, slot))
    }
}

/// Collects the statically known callees of `g`, including calls inside closure bodies.
///
/// An argument view marks its callee too: when a later argument never returns, the call itself
/// is not in the graph, but forming the view still consults the callee's summary.
fn callees(g: &Graph, found: &mut BTreeSet<usize>) {
    found.extend(
        g.locals
            .iter()
            .filter_map(|l| l.argument.map(|a| a.callee as usize)),
    );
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
