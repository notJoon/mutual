//! View-side facts of the forward traversal in [`crate::flow`]: slot liveness runs backwards
//! once per graph ([`Layout`]); origins, holes, and invalidated saved views run forwards in
//! [`State`], one transition per step of the traversal. A reborrow carries its ancestors'
//! permissions, but a parent cannot act for its child.
//!
//! A call to a callee with a known summary is one transition at the call site. An argument view
//! formed for such a call borrows only the `use` places of its parameter, each in its own mode,
//! and holds the storage they resolve to as the loan's footprint, so sibling arguments and later
//! argument evaluation conflict with it only there; a place reached through an opaque view widens
//! to the owner that view may point into. Forming the argument checks no initialization beyond
//! the views it is reached through: once every argument is evaluated, the call resolves its `use`
//! and `ret` places through the argument loans, checks that storage against owner moves and
//! holes, and accesses its footprint. The result components are then formed in order at the `ret` origins, each against the
//! loans that outlive the call and the components formed before it, as `(&p, &mut q)` written
//! there would be; opaque origins are not formed. Every access is recorded at the places it
//! resolves to for the `use` summary of the checked function (see [`crate::summary`]), and a view
//! slot the body binds to a name must be live right after its definition, so a call never skips
//! the formation check of a view its caller would drop.
//!
//! Joins union the facts arriving along each path: the loans of a slot are alternatives, an
//! invalidated saved view keeps the first invalidating use seen, a loan carried around a loop
//! on either path stays marked, and holes join like owner moves ([`ownership::join_dead`]): a
//! hole open on one path only becomes partial, which a linear store through the view rejects.
//!
//! An assignment is checked in phases ([`Assignment`]) so the traversal can run the owner
//! transition of each item before its loan transition: operands, closure captures, the entry
//! and footprint accesses of a call with a known summary, view formation, call results, and the
//! store into the destination.
use crate::cfg::{
    Action, Exit, Graph, Id, Input, Operand, Place, PrefixOrigin, Projection, Rhs, ScopeRole,
    Transfer,
};
use crate::ownership::{self, around, join_dead, Dead, DeadPlaces};
use crate::summary::{
    param_target, record_use, Known, Origin, Reach, Summaries, Summary, UseMode, Uses,
};
use crate::{Diagnostic, DiagnosticKind};
use infer::{Checked, Grade, InferredType, Mode};
use std::cell::{Cell, RefCell};
use std::collections::{BTreeMap, BTreeSet, VecDeque};
use syntax::TextRange;

pub(crate) type Slots = BTreeSet<Place>;
/// Invalidated saved views, with the owner access and owner that invalidated each.
type Invalid = BTreeMap<Place, (TextRange, String)>;
type Loans = BTreeSet<Loan>;
pub(crate) type Origins = BTreeMap<Place, Loans>;
/// The storage a footprint call may access through one argument view, resolved through the
/// loans at the call, each place in its strongest mode.
type Footprint = BTreeMap<Place, UseMode>;

// Source offsets are session-relative, including in successive REPL submissions.
#[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
struct Site {
    offset: u32,
    slot: Place,
}

#[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) struct Loan {
    site: Site,
    end: u32,
    pub(crate) target: Place,
    exclusive: bool,
    // An argument loan of a footprint call conflicts only within its footprint; its target still
    // names the whole argument place for resolving the views formed through it.
    extent: Option<Footprint>,
    scope: Option<ScopeRole>,
    ancestors: BTreeSet<Site>,
    // A call may return an unknown projection of this target.
    pub(crate) opaque: bool,
}

impl Loan {
    fn new(
        slot: &Place,
        target: Place,
        mode: Mode,
        parent: Option<&Loan>,
        span: TextRange,
    ) -> Self {
        let mut ancestors = BTreeSet::new();
        if let Some(loan) = parent {
            ancestors.clone_from(&loan.ancestors);
            ancestors.insert(loan.site.clone());
        }
        Self {
            site: Site {
                offset: span.start().into(),
                slot: slot.clone(),
            },
            end: span.end().into(),
            target,
            exclusive: mode == Mode::Mut,
            extent: None,
            scope: None,
            ancestors,
            opaque: parent.is_some_and(|l| l.opaque),
        }
    }

    fn span(&self) -> TextRange {
        TextRange::new(self.site.offset.into(), self.end.into())
    }

    fn covers_place(&self, p: &Place) -> bool {
        match &self.extent {
            Some(extent) => extent.keys().any(|place| covers(place, p)),
            None => covers(&self.target, p),
        }
    }

    fn conflicts(&self, target: &Place, write: bool) -> bool {
        let Some(extent) = &self.extent else {
            return (write || self.exclusive) && storage_overlaps(&self.target, target);
        };
        extent.iter().any(|(place, mode)| {
            (write || *mode == UseMode::Write) && storage_overlaps(place, target)
        })
    }

    fn conflicts_loan(&self, other: &Self) -> bool {
        let Some(extent) = &other.extent else {
            return self.conflicts(&other.target, other.exclusive);
        };
        extent
            .iter()
            .any(|(place, mode)| self.conflicts(place, *mode == UseMode::Write))
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Access {
    Read,
    Write,
    Move,
    Drop,
    Borrow(Mode),
}

impl Access {
    fn writes(self) -> bool {
        !matches!(self, Self::Read | Self::Borrow(Mode::Shared))
    }

    /// Describes the attempted access to `place` as it follows "cannot".
    fn action(self, place: &str) -> String {
        match self {
            Self::Read => format!("read {place}"),
            Self::Write => format!("write {place}"),
            Self::Move => format!("move {place}"),
            Self::Drop => format!("drop {place}"),
            Self::Borrow(Mode::Mut) => format!("borrow {place} as exclusive"),
            Self::Borrow(Mode::Shared) => format!("borrow {place} as shared"),
        }
    }
}

const BEFORE_USE: &str = " before this use";

fn error(span: TextRange, msg: impl Into<String>) -> Diagnostic {
    Diagnostic::new(DiagnosticKind::Ownership, span, msg)
}

// A parameter slot and its external referent occupy different storage.
fn covers(p: &Place, q: &Place) -> bool {
    p.contains(q) && !q.1[p.1.len()..].contains(&Projection::Deref)
}

fn storage_overlaps(a: &Place, b: &Place) -> bool {
    covers(a, b) || covers(b, a)
}

fn deref(slot: &Place) -> Place {
    let mut p = slot.clone();
    p.1.push(Projection::Deref);
    p
}

fn split(p: &Place) -> Option<(Place, &[Projection])> {
    let i = p.1.iter().position(|x| *x == Projection::Deref)?;
    Some((Place(p.0, p.1[..i].to_vec()), &p.1[i + 1..]))
}

pub(crate) fn place(v: &Operand) -> Option<&Place> {
    match &v.0 {
        Input::Read(p) | Input::Move(p) => Some(p),
        _ => None,
    }
}

/// The view slots of one graph and the facts about them that do not flow: their modes, which
/// are parameters, which are saved, where linear values live, and the `use` footprint the body
/// accumulates.
pub(crate) struct Layout<'a> {
    pub graph: &'a Graph,
    pub types: &'a Checked,
    modes: BTreeMap<Place, Mode>,
    nested: BTreeMap<Place, Mode>,
    parameters: BTreeMap<Place, Mode>,
    uses: RefCell<Uses>,
    saved: Slots,
    linear_targets: Slots,
    pub summaries: &'a Summaries,
    // The point being checked, where a search for the next use of a view starts: a step, or the
    // point after it once the step's own accesses are done.
    at: Cell<(usize, usize)>,
}

impl<'a> Layout<'a> {
    pub fn new(types: &'a Checked, g: &'a Graph, summaries: &'a Summaries) -> Self {
        let mut nested = BTreeMap::new();
        let mut linear_targets = Slots::new();
        let mut parameters = BTreeMap::new();
        let mut modes = BTreeMap::new();
        for (i, l) in g.locals.iter().enumerate() {
            let id = i as u32;
            if l.grade == Grade::Linear {
                linear_targets.insert(Place(id, vec![]));
            }
            if let Some(mode) = l.view {
                modes.insert(Place(id, vec![]), mode);
                continue;
            }
            let Some(ty) = l.type_id else { continue };
            for info in types.referents(ty) {
                let slot = Place(
                    id,
                    info.path
                        .iter()
                        .map(|v| v.map_or(Projection::Deref, Projection::Field))
                        .collect(),
                );
                if info.grade == Grade::Linear {
                    linear_targets.insert(deref(&slot));
                }
                let mode = if let Some(i) = slot.1.iter().rposition(|p| *p == Projection::Deref) {
                    // Referents arrive parent first. A shared parent limits every nested call
                    // access.
                    let parent = Place(id, slot.1[..i].to_vec());
                    let mode = match nested.get(&parent).or_else(|| modes.get(&parent)) {
                        Some(Mode::Shared) => Mode::Shared,
                        _ => info.mode,
                    };
                    nested.insert(slot.clone(), mode);
                    mode
                } else {
                    modes.insert(slot.clone(), info.mode);
                    info.mode
                };
                if id < g.result && !l.saved {
                    parameters.insert(slot, mode);
                }
            }
        }
        let saved = modes
            .keys()
            .filter(|p| g.locals[p.0 as usize].saved)
            .cloned()
            .collect();
        Self {
            graph: g,
            types,
            modes,
            nested,
            parameters,
            uses: RefCell::new(Uses::new()),
            saved,
            linear_targets,
            summaries,
            at: Cell::new((0, 0)),
        }
    }

    /// Sets the point being checked.
    pub fn position(&self, at: (usize, usize)) {
        self.at.set(at);
    }

    /// The summary of the checked function from the loans its result slots hold at every
    /// `Return` and the parameter accesses recorded during the traversal.
    pub fn summary(&self, results: &Origins) -> Summary {
        let result_slots = self.modes.keys().filter(|slot| slot.0 == self.graph.result);
        Summary::new(self.graph, result_slots, results, self.uses.take())
    }

    fn storage_type(&self, place: &Place) -> Option<&InferredType> {
        let mut ty = self
            .types
            .type_at(self.graph.locals[place.0 as usize].type_id?)?;
        for projection in &place.1 {
            ty = match (ty, projection) {
                (InferredType::Ref(_, inner), Projection::Deref) => inner,
                (InferredType::Tuple(fields), Projection::Field(i)) => fields.get(*i)?,
                _ => return None,
            };
        }
        Some(ty)
    }

    fn record_use(&self, target: &Place, write: bool) {
        let Some((slot, path)) = param_target(self.graph, target) else {
            return;
        };
        let mode = match self.parameters.get(&slot) {
            Some(Mode::Shared) => UseMode::Read,
            _ if write => UseMode::Write,
            _ => UseMode::Read,
        };
        record_use(&mut self.uses.borrow_mut(), slot, path, mode);
    }

    fn uses(&self, live: &mut Slots, p: &Place) {
        if let Some((slot, _)) = split(p) {
            live.insert(slot);
        } else {
            live.extend(self.modes.keys().filter(|slot| p.contains(slot)).cloned());
        }
    }

    #[cfg(debug_assertions)]
    fn verify_operand(&self, v: &Operand, live: &Slots) {
        if let Some(p) = place(v) {
            let covered = self
                .modes
                .keys()
                .filter(|slot| covers(p, slot))
                .all(|slot| live.contains(slot));
            debug_assert!(
                covered && split(p).is_none_or(|(slot, _)| live.contains(&slot)),
                "view operand missing from backward liveness"
            );
        }
    }

    fn before(&self, action: &Action, live: &mut Slots) {
        match action {
            Action::Drop(id) | Action::DropRest(id) => live.retain(|slot| slot.0 != *id),
            Action::Unpack { root, fields } => {
                for f in fields {
                    live.retain(|slot| slot.0 != f.binding);
                }
                self.uses(live, &Place(*root, vec![]));
            }
            Action::Assign { dst: p, rhs, .. } => {
                live.retain(|slot| !p.contains(slot));
                if let Some((slot, _)) = split(p) {
                    live.insert(slot);
                }
                for v in rhs.operands() {
                    if let Some(src) = place(v) {
                        self.uses(live, src);
                    }
                }
                if let Rhs::Borrow(_, src) | Rhs::Freeze(src) = rhs {
                    self.uses(live, src);
                }
            }
            _ => {}
        }
    }

    fn exit_live(&self, exit: &Exit, entries: &[Slots]) -> Slots {
        let mut live = Slots::new();
        for next in exit.successors() {
            live.extend(entries[next].iter().cloned());
        }
        if let Exit::If(v, ..) | Exit::Return(v) = exit {
            if let Some(p) = place(v) {
                self.uses(&mut live, p);
            }
        }
        live
    }

    /// The live view slots before every step and at the exit of every block.
    pub fn liveness(&self) -> Vec<Vec<Slots>> {
        let blocks = &self.graph.blocks;
        let mut entries = vec![Slots::new(); blocks.len()];
        let mut preds = vec![vec![]; blocks.len()];
        let mut queue: VecDeque<_> = (0..blocks.len()).rev().collect();
        for (i, b) in blocks.iter().enumerate() {
            for next in b.exit.as_ref().unwrap().0.successors() {
                preds[next].push(i);
            }
        }
        while let Some(i) = queue.pop_front() {
            let b = &blocks[i];
            let mut live = self.exit_live(&b.exit.as_ref().unwrap().0, &entries);
            for (a, _) in b.steps.iter().rev() {
                self.before(a, &mut live);
            }
            if entries[i] != live {
                entries[i] = live;
                queue.extend(&preds[i]);
            }
        }
        blocks
            .iter()
            .map(|b| {
                let mut live = self.exit_live(&b.exit.as_ref().unwrap().0, &entries);
                let mut states = vec![live.clone()];
                for (action, _) in b.steps.iter().rev() {
                    self.before(action, &mut live);
                    states.push(live.clone());
                }
                states.reverse();
                states
            })
            .collect()
    }

    /// Finds the nearest later use of a view slot on a path where it stays live.
    fn next_use(&self, slot: &Place) -> Option<TextRange> {
        let blocks = &self.graph.blocks;
        let mut seen = vec![false; blocks.len()];
        let mut queue = VecDeque::from([self.at.get()]);
        'blocks: while let Some((i, from)) = queue.pop_front() {
            let b = &blocks[i];
            for (action, sp) in b.steps.iter().skip(from) {
                let mut used = Slots::new();
                self.before(action, &mut used);
                if used.contains(slot) {
                    return Some(*sp);
                }
                let mut kept = Slots::from([slot.clone()]);
                self.before(action, &mut kept);
                if !kept.contains(slot) {
                    continue 'blocks;
                }
            }
            let exit = &b.exit.as_ref().unwrap().0;
            if let Exit::If(v, ..) | Exit::Return(v) = exit {
                let mut used = Slots::new();
                if let Some(p) = place(v) {
                    self.uses(&mut used, p);
                }
                if used.contains(slot) {
                    return Some(v.1);
                }
            }
            for next in exit.successors() {
                if !std::mem::replace(&mut seen[next], true) {
                    queue.push_back((next, 0));
                }
            }
        }
        None
    }
}

/// View facts at one program point. See the module documentation for the join rules.
#[derive(Default, Clone)]
pub(crate) struct State {
    #[cfg(debug_assertions)]
    unreachable: bool,
    origins: Origins,
    invalid: Invalid,
    // Places moved out through an exclusive view, relative to the view, and not yet refilled.
    // A linear store needs a hole that is not partial.
    holes: DeadPlaces,
    // Sites whose loans may have come around a loop since they were created. Only messages use it.
    carried: BTreeSet<Site>,
}

impl State {
    /// Adds the loan of every parameter view slot at the entry of the graph.
    pub fn parameters(&mut self, layout: &Layout) {
        for (slot, &mode) in &layout.parameters {
            let loan = Loan::new(slot, deref(slot), mode, None, layout.graph.entry_span);
            self.origins.entry(slot.clone()).or_default().insert(loan);
        }
    }

    /// Joins the facts arriving along one more path and reports whether anything changed.
    pub fn join(&mut self, other: &Self) -> bool {
        let count = (self.invalid.len(), self.carried.len());
        for (slot, site) in &other.invalid {
            self.invalid
                .entry(slot.clone())
                .or_insert_with(|| site.clone());
        }
        self.carried.extend(other.carried.iter().cloned());
        let mut changed = count != (self.invalid.len(), self.carried.len());
        #[cfg(debug_assertions)]
        {
            changed |= self.unreachable && !other.unreachable;
            self.unreachable &= other.unreachable;
        }
        for (slot, loans) in &other.origins {
            let entry = self.origins.entry(slot.clone()).or_default();
            let len = entry.len();
            entry.extend(loans.iter().cloned());
            changed |= entry.len() != len;
        }
        let holes = join_dead(&mut self.holes, &other.holes);
        changed || holes
    }

    /// Marks the facts as carried around a back edge.
    pub fn around(&mut self) {
        self.carried
            .extend(self.origins.values().flatten().map(|l| l.site.clone()));
        around(&mut self.holes);
    }

    /// Forgets the loop markers when the body ends. No hole is open then: the return has
    /// checked every refill.
    pub fn forget_loops(&mut self) {
        debug_assert!(self.holes.is_empty(), "hole open at a return");
        self.carried.clear();
    }

    /// The saved view slots invalidated by a later use of their owner.
    pub fn invalidated(&self) -> impl Iterator<Item = &Place> {
        self.invalid.keys()
    }

    /// Forgets every fact about locals that `keep` rejects.
    pub fn retain(&mut self, keep: impl Fn(Id) -> bool) {
        self.origins.retain(|p, _| keep(p.0));
        self.invalid.retain(|p, _| keep(p.0));
        self.holes.retain(|p, _| keep(p.0));
        self.carried.retain(|site| keep(site.slot.0));
    }

    fn targets(&self, p: &Place) -> Vec<(Place, Option<&Loan>)> {
        let mut paths = vec![(Place(p.0, vec![]), None::<&Loan>)];
        for proj in &p.1 {
            match proj {
                Projection::Index { .. } | Projection::Field(_) => {
                    for (target, via) in &mut paths {
                        if !via.is_some_and(|l| l.opaque) {
                            target.1.push(*proj);
                        }
                    }
                }
                Projection::Deref => {
                    paths = paths
                        .into_iter()
                        .flat_map(|(target, via)| {
                            self.origins
                                .iter()
                                .filter(move |(slot, _)| {
                                    **slot == target
                                        || via.is_some_and(|l| l.opaque) && covers(&target, slot)
                                })
                                .flat_map(|(_, ls)| ls.iter().map(|l| (l.target.clone(), Some(l))))
                        })
                        .collect();
                }
            }
        }
        paths
    }

    // A live view into a tuple also keeps the loans stored inside that tuple live.
    fn reachable<'a>(&'a self, seeds: impl Iterator<Item = &'a Loan>) -> BTreeSet<&'a Loan> {
        let mut queue: Vec<_> = seeds.collect();
        let mut found = BTreeSet::new();
        while let Some(loan) = queue.pop() {
            if found.insert(loan) {
                for (_, children) in self.origins.iter().filter(|(p, _)| loan.covers_place(p)) {
                    queue.extend(children);
                }
            }
        }
        found
    }

    /// Describes a place, naming what a temporary view points to.
    fn describe(&self, layout: &Layout, p: &Place) -> String {
        let g = layout.graph;
        if g.locals[p.0 as usize].name.is_none() {
            if let Some((target, _)) = self
                .targets(p)
                .into_iter()
                .find(|(target, _)| g.locals[target.0 as usize].name.is_some())
            {
                return g.describe(&target);
            }
        }
        g.describe(p)
    }

    // Adds where the holder of a conflicting loan is used next, which keeps the loan live.
    fn later_use(
        layout: &Layout,
        d: Diagnostic,
        holder: Option<&Place>,
        previous: bool,
    ) -> Diagnostic {
        // A loop or guard loan lasts until its scope ends, which its creation note already says.
        let Some(holder) = holder.filter(|h| layout.graph.locals[h.0 as usize].scope.is_none())
        else {
            return d;
        };
        let Some(at) = layout.next_use(holder) else {
            return d;
        };
        match layout.graph.name(&Place(holder.0, vec![])) {
            Some(name) if previous => d.note(
                at,
                format!("`{name}` still holds that borrow and is used here"),
            ),
            _ => d.note(at, "borrow later used here"),
        }
    }

    fn access(
        &mut self,
        layout: &Layout,
        p: &Place,
        access: Access,
        live: &Slots,
        sp: TextRange,
    ) -> Result<(), Diagnostic> {
        if let Some((slot, site)) = self
            .invalid
            .iter()
            .find(|(slot, _)| access != Access::Drop && slot.overlaps(p))
        {
            let message = format!(
                "view {} was invalidated by a later use of its owner",
                layout.graph.describe(slot)
            );
            let (at, owner) = site;
            return Err(error(sp, message).note(*at, format!("owner {owner} used here")));
        }
        #[cfg(debug_assertions)]
        if let Some((slot, _)) = split(p) {
            debug_assert!(
                self.unreachable
                    || self
                        .origins
                        .get(&slot)
                        .is_some_and(|loans| !loans.is_empty()),
                "live dereferenced view has no origin"
            );
        }
        let write = access.writes();
        let mut accesses = Vec::new();
        for prefix in p.deref_prefixes() {
            accesses.extend(self.targets(&prefix).into_iter().map(|path| (path, true)));
        }
        accesses.extend(self.targets(p).into_iter().map(|path| (path, false)));
        // Loop, guard, and pending-argument loans stay active until their hidden locals are dropped.
        let scope_loans = self.origins.keys().filter(|slot| {
            layout.graph.locals[slot.0 as usize]
                .scope
                .is_some_and(ScopeRole::holds_loan)
                && !live.contains(*slot)
        });
        let held: Vec<(Option<&Place>, &Loan)> = live
            .iter()
            .map(|slot| (Some(slot), slot))
            .chain(scope_loans.map(|slot| (None, slot)))
            .filter(|(_, slot)| access != Access::Drop || slot.0 != layout.graph.result)
            .flat_map(|(holder, slot)| {
                self.reachable(self.origins.get(slot).into_iter().flatten())
                    .into_iter()
                    .map(move |loan| (holder, loan))
            })
            .collect();
        let name = || self.describe(layout, p);
        // A moved view keeps pointing where its reborrows point, so the two would alias.
        if access == Access::Move {
            let moved: BTreeSet<&Site> = self
                .origins
                .iter()
                .filter(|(slot, _)| p.contains(slot))
                .flat_map(|(_, held)| held.iter().map(|loan| &loan.site))
                .collect();
            if let Some((holder, loan)) = held
                .iter()
                .find(|(_, loan)| loan.ancestors.iter().any(|site| moved.contains(site)))
            {
                let d = error(sp, format!("cannot move {} while it is reborrowed", name()))
                    .note(loan.span(), "reborrow created here");
                return Err(Self::later_use(layout, d, *holder, false));
            }
        }
        let mut invalid = Invalid::new();
        for ((target, via), through_prefix) in accesses {
            if access != Access::Drop && (through_prefix || !matches!(access, Access::Borrow(_))) {
                layout.record_use(&target, write);
            }
            if let Some(view) = via.filter(|l| write && !l.exclusive) {
                let message = match access {
                    Access::Move => format!("cannot move {} out of a shared view", name()),
                    _ => format!("cannot {} through a shared view", access.action(&name())),
                };
                let mut d = error(sp, message);
                if view.span() != layout.graph.entry_span {
                    d = d.note(view.span(), "shared view created here");
                }
                if access == Access::Move {
                    d = d.help("only Copy values can be taken through `&`");
                }
                return Err(d);
            }
            let conflicts = |loan: &Loan| {
                !via.is_some_and(|l| l.site == loan.site || l.ancestors.contains(&loan.site))
                    && loan.conflicts(&target, write)
            };
            // Only session owners can outlive the submission. Local escapes are checked at Return.
            if layout.graph.locals[target.0 as usize].saved {
                let owner = (sp, layout.graph.describe(&target));
                invalid.extend(
                    layout
                        .saved
                        .difference(live)
                        .filter(|slot| {
                            self.origins.get(*slot).is_some_and(|origins| {
                                self.reachable(origins.iter()).into_iter().any(conflicts)
                            })
                        })
                        .map(|slot| (slot.clone(), owner.clone())),
                );
            }
            for &(holder, loan) in &held {
                // Following a guarded or pending view slot reads the slot, even for a write to its referent.
                if through_prefix && matches!(loan.scope, Some(ScopeRole::DerefPrefix(_))) {
                    continue;
                }
                if !conflicts(loan) {
                    continue;
                }
                let previous = self.carried.contains(&loan.site);
                let (message, created) = match loan.scope {
                    Some(ScopeRole::GuardSubject | ScopeRole::DerefPrefix(PrefixOrigin::Guard)) => {
                        (
                            "cannot move or modify the match subject in a guard".to_owned(),
                            "match subject is shared during its guard",
                        )
                    }
                    Some(ScopeRole::DerefPrefix(PrefixOrigin::PendingArgument)) => (
                        format!(
                            "cannot {} while a pending argument borrows through it",
                            access.action(&name())
                        ),
                        "borrowed at the call",
                    ),
                    _ if access == Access::Drop => (
                        format!("{} goes out of scope while it is still borrowed", name()),
                        "borrow created here",
                    ),
                    _ if previous => (
                        format!(
                            "cannot {} while the borrow from the previous iteration is still live",
                            access.action(&name())
                        ),
                        "borrow created here in a previous iteration",
                    ),
                    Some(ScopeRole::Borrow) => (
                        format!("cannot {} while it is borrowed", access.action(&name())),
                        "borrowed here until the loop ends",
                    ),
                    _ => (
                        format!("cannot {} while it is borrowed", access.action(&name())),
                        "borrow created here",
                    ),
                };
                let d = error(sp, message).note(loan.span(), created);
                return Err(Self::later_use(layout, d, holder, previous));
            }
        }
        for (slot, site) in invalid {
            self.origins.remove(&slot);
            self.invalid.insert(slot, site);
        }
        Ok(())
    }

    fn refill_error(
        layout: &Layout,
        p: &Place,
        message: &str,
        sp: TextRange,
        hole: &Dead,
    ) -> Diagnostic {
        let mut d = error(
            sp,
            format!(
                "value moved out of {} is not put back{message}",
                layout.graph.describe(p)
            ),
        );
        if let Some(at) = hole.site {
            d = d.note(at, "value moved out here");
        }
        if let Some(name) = layout.graph.name(p) {
            d = d.help(format!("assign `{name} := ...` on every path"));
        }
        d
    }

    /// Requires every hole to be refilled before its view dies (`live`) or the function returns.
    pub fn check_holes(
        &self,
        layout: &Layout,
        live: Option<&Slots>,
        message: &str,
        sp: TextRange,
    ) -> Result<(), Diagnostic> {
        for (hole, dead) in &self.holes {
            if live.is_none_or(|slots| !slots.contains(&split(hole).unwrap().0)) {
                return Err(Self::refill_error(layout, hole, message, sp, dead));
            }
        }
        Ok(())
    }

    fn initialized(
        &self,
        layout: &Layout,
        sp: TextRange,
        overlaps: impl Fn(&Place) -> bool,
    ) -> Result<(), Diagnostic> {
        if let Some((hole, dead)) = self.holes.iter().find(|(hole, _)| overlaps(hole)) {
            return Err(Self::refill_error(layout, hole, BEFORE_USE, sp, dead));
        }
        Ok(())
    }

    fn value(&self, layout: &Layout, p: &Place) -> Origins {
        let mut value = Origins::new();
        for slot in layout
            .modes
            .keys()
            .chain(layout.nested.keys())
            .filter(|slot| covers(p, slot))
        {
            let loans: Loans = self
                .targets(&deref(slot))
                .into_iter()
                .filter_map(|(_, via)| via.cloned())
                .collect();
            #[cfg(debug_assertions)]
            debug_assert!(
                self.unreachable || !layout.modes.contains_key(slot) || !loans.is_empty(),
                "live view operand has no origin"
            );
            if !loans.is_empty() {
                value.insert(Place(p.0, slot.1[p.1.len()..].to_vec()), loans);
            }
        }
        value
    }

    fn call_access(
        &mut self,
        layout: &Layout,
        p: &Place,
        live: &Slots,
        sp: TextRange,
    ) -> Result<(), Diagnostic> {
        for (slot, mode) in layout
            .modes
            .iter()
            .chain(&layout.nested)
            .filter(|(slot, _)| p.contains(slot))
        {
            let access = if *mode == Mode::Shared {
                Access::Read
            } else {
                Access::Write
            };
            self.access(layout, &deref(slot), access, live, sp)?;
        }
        Ok(())
    }

    /// Accesses what a footprint call reaches behind the view slots of the argument `v` passed
    /// for `param`: each `use` place in its own mode, so a `Read` path of a `&mut` slot is only
    /// read.
    pub fn footprint(
        &mut self,
        layout: &Layout,
        (known, param): (&Known, Id),
        v: &Operand,
        live: &Slots,
    ) -> Result<(), Diagnostic> {
        let Some(p) = place(v) else {
            return Ok(());
        };
        for (place, reach) in known.places(param, p, false) {
            let access = match reach {
                Reach::Use(UseMode::Read) => Access::Read,
                Reach::Use(UseMode::Write) => Access::Write,
                Reach::Ret => continue,
            };
            self.access(layout, &place, access, live, v.1)?;
        }
        Ok(())
    }

    /// Requires the storage an entry place of a footprint call resolves to, and the view slots
    /// passed on the way, to be initialized at the call: neither moved by its owner (`dead`, the
    /// owner state at the call) nor moved through a view (`holes`). `argument` is the operand
    /// passed, whose own storage the operand transfer already checked.
    fn entry_initialized(
        &self,
        layout: &Layout,
        dead: &DeadPlaces,
        argument: &Place,
        place: &Place,
        sp: TextRange,
    ) -> Result<(), Diagnostic> {
        let skip = argument.deref_prefixes().count() + 1;
        for p in place.deref_prefixes().skip(skip).chain([place.clone()]) {
            for (target, _) in self.targets(&p) {
                ownership::access(layout.graph, dead, &target, sp, false)?;
                self.initialized(layout, sp, |hole| {
                    self.targets(hole)
                        .iter()
                        .any(|(h, _)| storage_overlaps(h, &target))
                })?;
            }
        }
        Ok(())
    }

    /// Checks the entry of a footprint call through the argument `v` passed for `param`: each
    /// place the callee uses or returns behind it must be initialized, against the owner state
    /// `dead` at the call. This is the only initialization check of a footprint call, so `&p`
    /// and `&*v` for the same storage get the same verdict.
    pub fn entry(
        &self,
        layout: &Layout,
        (known, param): (&Known, Id),
        v: &Operand,
        dead: &DeadPlaces,
    ) -> Result<(), Diagnostic> {
        let Some(p) = place(v) else {
            return Ok(());
        };
        for (entry, _) in known.places(param, p, false) {
            self.entry_initialized(layout, dead, p, &entry, v.1)?;
        }
        Ok(())
    }

    /// Loans for one result view slot from the callee's `ret`: each origin is formed at the call
    /// in the result mode, against the loans held by `live`, and resolved through the argument's
    /// own origins. The origins of one slot are alternatives, so they are not checked against
    /// each other. An opaque origin is not formed by the caller: the callee's footprint already
    /// covers the storage it may point into, and a conflicting use is caught when it happens.
    fn returned<'a>(
        &mut self,
        layout: &Layout,
        call: &CallSite,
        origins: impl Iterator<Item = &'a Origin>,
        slot: &Place,
        mode: Mode,
        live: &Slots,
    ) -> Result<Option<Loans>, Diagnostic> {
        let mut loans = Loans::new();
        for origin in origins {
            let Some(place) = origin.in_caller(call.args) else {
                return Ok(None);
            };
            if !origin.opaque {
                self.access(layout, &place, Access::Borrow(mode), live, call.sp)?;
            }
            for (target, via) in self.targets(&place) {
                let Some(via) = via else {
                    return Ok(None);
                };
                let mut loan = Loan::new(slot, target, mode, Some(via), call.sp);
                loan.opaque |= origin.opaque;
                loans.insert(loan);
            }
        }
        Ok(Some(loans))
    }

    /// Loans of the result view slots under `dst`. With a known summary the slots are formed in
    /// order at the callee's `ret` origins, each against the loans that outlive the call and the
    /// slots formed before it, as the components of an inline tuple `(&mut a, &mut b)` are; so
    /// two components of one call cannot conflict even when the result is dropped. Without a
    /// summary nothing is formed and every slot gets opaque loans on every loan `args` the
    /// arguments hold. Slots the call never fills get no loan.
    fn call_results(
        &mut self,
        layout: &Layout,
        call: &CallSite,
        dst: &Place,
        after: &Slots,
        args: &Loans,
    ) -> Result<Origins, Diagnostic> {
        let mut result = Origins::new();
        let mut live: Slots = after.iter().filter(|p| !dst.contains(p)).cloned().collect();
        for (slot, mode) in &layout.modes {
            if !dst.contains(slot) {
                continue;
            }
            let key = &slot.1[dst.1.len()..];
            let loans = match call.known {
                Some(known) => {
                    let origins = known.origins(key);
                    let loans = self.returned(layout, call, origins, slot, *mode, &live)?;
                    debug_assert!(loans.is_some(), "could not resolve a static result origin");
                    loans
                }
                None => None,
            }
            .unwrap_or_else(|| {
                args.iter()
                    .map(|parent| {
                        let target = parent.target.clone();
                        let mut loan = Loan::new(slot, target, *mode, Some(parent), call.sp);
                        loan.opaque = true;
                        loan
                    })
                    .collect()
            });
            // Returning a view requires a source loan. Without one the call cannot return.
            #[cfg(debug_assertions)]
            if loans.is_empty() {
                self.unreachable = true;
            }
            if !loans.is_empty() {
                // The slots formed so far hold their loans while the next one is formed.
                self.origins.insert(slot.clone(), loans.clone());
                live.insert(slot.clone());
                result.insert(slot.clone(), loans);
            }
        }
        Ok(result)
    }

    /// Forms the view `dst = &p` (or locks `p` for a `Freeze`). An argument view of a footprint
    /// call borrows only the `use` places of its parameter, each in its own mode, and holds the
    /// storage they resolve to as the loan's footprint, so a place reached through an opaque view
    /// widens to the owner that view may point into; any other view borrows all of `p`.
    fn form_view(
        &mut self,
        layout: &Layout,
        dst: &Place,
        rhs: &Rhs,
        live: &Slots,
        sp: TextRange,
    ) -> Result<Origins, Diagnostic> {
        let argument = match rhs {
            Rhs::Borrow(..) => layout.summaries.argument(layout.graph, dst),
            _ => None,
        };
        let (mode, p) = match rhs {
            Rhs::Borrow(mode, p) => {
                // An argument view of a footprint call reads only the views it is reached
                // through; the call checks the places it enters once every argument is evaluated.
                if argument.is_some() {
                    for prefix in p.deref_prefixes() {
                        self.initialized(layout, sp, |hole| storage_overlaps(&prefix, hole))?;
                    }
                } else {
                    self.initialized(layout, sp, |hole| p.overlaps(hole))?;
                }
                (*mode, p)
            }
            Rhs::Freeze(p) => {
                self.initialized(layout, sp, |hole| storage_overlaps(p, hole))?;
                (Mode::Shared, p)
            }
            _ => return Ok(Origins::new()),
        };
        let uses: Option<Vec<(Place, UseMode)>> = argument.map(|(known, param)| {
            known
                .places(param, p, true)
                .into_iter()
                .filter_map(|(place, reach)| match reach {
                    Reach::Use(m) => Some((place, m)),
                    Reach::Ret => None,
                })
                // A use place behind a view slot of the argument that holds no loan was moved
                // out with its owner; the call's entry check reports it.
                .filter(|(place, _)| !self.targets(place).is_empty())
                .collect()
        });
        let extent = match &uses {
            Some(uses) => {
                // An empty footprint still reads the views the argument is reached through.
                if uses.is_empty() {
                    for prefix in p.deref_prefixes() {
                        self.access(layout, &prefix, Access::Read, live, sp)?;
                    }
                }
                for (place, m) in uses {
                    self.access(layout, place, Access::Borrow(m.mode()), live, sp)?;
                }
                let mut footprint = Footprint::new();
                for (place, m) in uses {
                    for (target, _) in self.targets(place) {
                        let mode = footprint.entry(target).or_insert(*m);
                        *mode = (*mode).max(*m);
                    }
                }
                Some(footprint)
            }
            None => {
                let access = match rhs {
                    Rhs::Freeze(_) => Access::Read,
                    _ => Access::Borrow(mode),
                };
                self.access(layout, p, access, live, sp)?;
                None
            }
        };
        let mut result = Origins::new();
        for (target, parent) in self.targets(p) {
            let mut loan = Loan::new(dst, target, mode, parent, sp);
            loan.extent.clone_from(&extent);
            loan.scope = layout.graph.locals[dst.0 as usize].scope;
            result.entry(dst.clone()).or_default().insert(loan);
        }
        Ok(result)
    }

    /// Rejects a loan in `result` that renews a live loan of its own site or ancestor site, so
    /// two generations of one site on a back edge cannot grant each other authority.
    fn renewal(
        &self,
        dst: &Place,
        result: &Origins,
        after: &Slots,
        sp: TextRange,
    ) -> Result<(), Diagnostic> {
        let surviving = self.reachable(
            after
                .iter()
                .filter(|p| !dst.contains(p))
                .filter_map(|p| self.origins.get(p))
                .flatten(),
        );
        for new in result.values().flatten() {
            if let Some(old) = surviving.iter().find(|old| {
                new.conflicts_loan(old)
                    && (old.site == new.site || old.ancestors.contains(&new.site))
            }) {
                let d = error(sp, "cannot renew a borrow while its previous loan is live");
                return Err(d.note(old.span(), "previous loan created here"));
            }
        }
        Ok(())
    }

    /// Reads or moves operand `i` of the assignment `a`, accessing what a `print` or a call
    /// without a summary reaches behind it, and collects the loans the value carries into the
    /// destination.
    pub fn operand<'a>(
        &mut self,
        layout: &Layout,
        a: &mut Assignment<'a>,
        i: usize,
        v: &'a Operand,
        live: &Slots,
    ) -> Result<(), Diagnostic> {
        #[cfg(debug_assertions)]
        layout.verify_operand(v, live);
        let Some(p) = place(v) else {
            return Ok(());
        };
        // Holes behind the views of a footprint argument are checked at the call's entry places.
        let parameter = a.call.as_ref().and_then(|call| call.parameter(i));
        self.initialized(layout, v.1, |hole| match parameter {
            Some(_) => storage_overlaps(p, hole),
            None => p.overlaps(hole),
        })?;
        let moving = matches!(v.0, Input::Move(_));
        self.access(
            layout,
            p,
            if moving { Access::Move } else { Access::Read },
            live,
            v.1,
        )?;
        let value = self.value(layout, p);
        if a.through_view && !value.is_empty() {
            return Err(error(a.sp, "cannot store a view through a view"));
        }
        if moving {
            a.moved.push(p);
        }
        if moving && p.1.contains(&Projection::Deref) {
            self.move_hole(layout, p, v.1)?;
        }
        // A call with a known summary accesses its footprint at the call site instead.
        if parameter.is_none() && matches!(a.rhs, Rhs::Call(..) | Rhs::Print(_)) {
            self.call_access(layout, p, live, v.1)?;
        }
        for (slot, loans) in value {
            let mut out = a.dst.clone();
            match a.rhs {
                Rhs::Make(..) => out.1.push(Projection::Field(i)),
                Rhs::Use(_) => {}
                Rhs::Call(..) => {
                    a.args
                        .extend(self.reachable(loans.iter()).into_iter().cloned());
                    continue;
                }
                _ => continue,
            }
            out.1.extend(slot.1);
            a.result.insert(out, loans);
        }
        Ok(())
    }

    /// Reads the local `p` a closure captures.
    pub fn capture(
        &mut self,
        layout: &Layout,
        p: &Place,
        live: &Slots,
        sp: TextRange,
    ) -> Result<(), Diagnostic> {
        self.access(layout, p, Access::Read, live, sp)
    }

    /// Forms the view a `Borrow` or `Freeze` assignment creates.
    pub fn form(
        &mut self,
        layout: &Layout,
        a: &mut Assignment,
        live: &Slots,
    ) -> Result<(), Diagnostic> {
        if matches!(a.rhs, Rhs::Borrow(..) | Rhs::Freeze(_)) {
            let formed = self.form_view(layout, a.dst, a.rhs, live, a.sp)?;
            a.result.extend(formed);
        }
        Ok(())
    }

    /// Forms the result views of a call.
    pub fn results(
        &mut self,
        layout: &Layout,
        a: &mut Assignment,
        after: &Slots,
    ) -> Result<(), Diagnostic> {
        if let Some(call) = &a.call {
            let formed = self.call_results(layout, call, a.dst, after, &a.args)?;
            a.result.extend(formed);
        }
        Ok(())
    }

    /// Stores into the destination: the holes it must not cover, the linear value it may not
    /// overwrite through a view, the loans it renews, and the write itself.
    pub fn store(
        &mut self,
        layout: &Layout,
        a: Assignment,
        after: &Slots,
        grade: Grade,
    ) -> Result<(), Diagnostic> {
        let Assignment {
            dst,
            rhs,
            sp,
            call,
            through_view,
            result,
            moved,
            args: _,
        } = a;
        for (hole, dead) in &self.holes {
            if dst.overlaps(hole) && !(covers(dst, hole) && split(dst).is_some()) {
                return Err(Self::refill_error(layout, hole, BEFORE_USE, sp, dead));
            }
        }
        if through_view
            && grade == Grade::Linear
            && !self.holes.get(dst).is_some_and(|hole| !hole.partial)
        {
            return Err(error(sp, "cannot overwrite a linear value through a view"));
        }
        for p in &moved {
            self.origins.retain(|k, _| !covers(p, k));
        }
        if matches!(rhs, Rhs::Borrow(..) | Rhs::Freeze(_)) || call.is_some() {
            self.renewal(dst, &result, after, sp)?;
        }
        self.holes.retain(|p, _| !dst.contains(p));
        self.origins.retain(|p, _| !covers(dst, p));
        self.invalid.retain(|p, _| !covers(dst, p));
        for loan in result.values().flatten() {
            self.carried.remove(&loan.site);
        }
        self.origins.extend(result);
        #[cfg(debug_assertions)]
        if call.is_some()
            && layout
                .nested
                .keys()
                .any(|slot| dst.contains(slot) && self.targets(&deref(slot)).is_empty())
        {
            self.unreachable = true;
        }
        self.access(layout, dst, Access::Write, after, sp)
    }

    /// Moves the whole `root` out for a destructuring and hands the loans inside it to the
    /// bindings of `fields`.
    pub fn unpack(
        &mut self,
        layout: &Layout,
        root: Id,
        fields: &[Transfer],
        live: &Slots,
        sp: TextRange,
    ) -> Result<(), Diagnostic> {
        let root = Place(root, vec![]);
        self.initialized(layout, sp, |hole| root.overlaps(hole))?;
        self.access(layout, &root, Access::Move, live, sp)?;
        for field in fields {
            let path = field.path.iter().copied().map(Projection::Field).collect();
            for (slot, loans) in self.value(layout, &Place(root.0, path)) {
                self.origins.insert(Place(field.binding, slot.1), loans);
            }
        }
        self.origins.retain(|k, _| !covers(&root, k));
        Ok(())
    }

    /// Ends the lifetime of `id`, which may not be borrowed, and drops the loans it holds.
    pub fn drop(
        &mut self,
        layout: &Layout,
        id: Id,
        live: &Slots,
        sp: TextRange,
    ) -> Result<(), Diagnostic> {
        let p = Place(id, vec![]);
        self.access(layout, &p, Access::Drop, live, sp)?;
        self.origins.retain(|k, _| !covers(&p, k));
        Ok(())
    }

    /// Reads the operand of an `If` or `Return` exit against the slots live at the block exit.
    pub fn exit_operand(
        &mut self,
        layout: &Layout,
        v: &Operand,
        live: &Slots,
        sp: TextRange,
    ) -> Result<(), Diagnostic> {
        #[cfg(debug_assertions)]
        layout.verify_operand(v, live);
        let Some(p) = place(v) else {
            return Ok(());
        };
        self.initialized(layout, sp, |hole| p.overlaps(hole))?;
        self.access(layout, p, Access::Read, live, v.1)
    }

    /// Checks a `Return`: every hole is refilled, no result or saved slot points at a local,
    /// and the loans of the result slots join `results` for the summary.
    pub fn returning(
        &self,
        layout: &Layout,
        results: &mut Origins,
        sp: TextRange,
    ) -> Result<(), Diagnostic> {
        let g = layout.graph;
        self.check_holes(layout, None, " before the function returns", sp)?;
        for (slot, loans) in &self.origins {
            if slot.0 != g.result && !layout.saved.contains(slot) {
                continue;
            }
            if let Some(l) = self.reachable(loans.iter()).into_iter().find(|l| {
                !l.target.1.contains(&Projection::Deref) && !g.locals[l.target.0 as usize].saved
            }) {
                let message = match g.name(&Place(l.target.0, vec![])) {
                    Some(name) => format!("returns a view of local `{name}`"),
                    None => "returns a view of a local".into(),
                };
                return Err(error(sp, message).note(l.span(), "borrow created here"));
            }
        }
        for (slot, loans) in self.origins.iter().filter(|(slot, _)| slot.0 == g.result) {
            results
                .entry(slot.clone())
                .or_default()
                .extend(loans.iter().cloned());
        }
        Ok(())
    }

    /// Records the hole a move through the view `p` leaves, unless `p` points into a linear
    /// value, which cannot be taken apart through a view.
    fn move_hole(&mut self, layout: &Layout, p: &Place, sp: TextRange) -> Result<(), Diagnostic> {
        let linear_root = |place: &Place| {
            layout
                .linear_targets
                .iter()
                .find(|root| *root != place && covers(root, place))
                .cloned()
        };
        let root = linear_root(p).or_else(|| {
            self.targets(p).iter().find_map(|(target, via)| {
                // A call result can point to an unknown field of its source.
                let opaque = via.is_some_and(|l| l.opaque)
                    && layout.linear_targets.contains(target)
                    && layout
                        .storage_type(target)
                        .zip(layout.storage_type(p))
                        .is_none_or(|(root, moved)| root != moved);
                linear_root(target).or_else(|| opaque.then(|| target.clone()))
            })
        });
        if let Some(root) = root {
            let message = format!(
                "cannot move out of {}: it points into linear value {}",
                self.describe(layout, p),
                self.describe(layout, &root)
            );
            return Err(error(sp, message).help(ownership::LINEAR_FIELD_HELP));
        }
        self.holes.insert(p.clone(), Dead::moved(sp));
        Ok(())
    }
}

/// One call being checked: the callee's known summary, its argument operands, and its span.
struct CallSite<'a> {
    known: Option<&'a Known>,
    args: &'a [Operand],
    sp: TextRange,
}

impl CallSite<'_> {
    /// The known summary and the parameter that operand `operand` of the assignment is passed
    /// for. Operand zero is the callee.
    fn parameter(&self, operand: usize) -> Option<(&Known, Id)> {
        Some((self.known?, operand.checked_sub(1)? as Id))
    }
}

/// The loan bookkeeping of one assignment across its phases: the call it makes, whether it
/// stores through a view, the loans the destination receives, the places it moves out of, and
/// the loans its call arguments hold.
pub(crate) struct Assignment<'a> {
    dst: &'a Place,
    rhs: &'a Rhs,
    sp: TextRange,
    call: Option<CallSite<'a>>,
    through_view: bool,
    result: Origins,
    moved: Vec<&'a Place>,
    args: Loans,
}

impl<'a> Assignment<'a> {
    /// The arguments of a call with a known summary, each with the parameter it is passed for.
    /// Their entry check and footprint accesses happen at the call site, once every argument is
    /// evaluated.
    pub fn arguments(&self) -> impl Iterator<Item = ((&Known, Id), &'a Operand)> {
        self.call
            .iter()
            .filter_map(|call| Some((call.known?, call.args)))
            .flat_map(|(known, args)| {
                args.iter()
                    .enumerate()
                    .map(move |(i, v)| ((known, i as Id), v))
            })
    }

    pub fn new(layout: &Layout<'a>, dst: &'a Place, rhs: &'a Rhs, sp: TextRange) -> Self {
        let call = match rhs {
            Rhs::Call(callee, xs) => Some(CallSite {
                known: match callee.0 {
                    Input::Function(id) => layout.summaries.known(id),
                    _ => None,
                },
                args: xs,
                sp,
            }),
            _ => None,
        };
        Self {
            dst,
            rhs,
            sp,
            call,
            through_view: dst.1.contains(&Projection::Deref),
            result: Origins::new(),
            moved: Vec::new(),
            args: Loans::new(),
        }
    }
}

impl Layout<'_> {
    /// Reports a view slot of a named local that the body defines and never uses: the slot is
    /// dead right after the definition that fills it, so the loan it would hold dies at once. A
    /// bound view must be used, so the accesses the summary records and the formation checks a
    /// call performs cover every view the body names. Views discarded with `_` or in an
    /// expression statement, parameters, saved REPL bindings, and the temporaries lowering
    /// introduces for arguments and scoped loans are exempt. The item of a consuming loop is
    /// never a view slot.
    pub fn unused_view(&self, points: &[Vec<Slots>]) -> Option<Diagnostic> {
        let g = self.graph;
        let named = |slot: &&Place| {
            let local = &g.locals[slot.0 as usize];
            slot.0 > g.result
                && local.name.is_some()
                && !(local.hidden
                    || local.saved
                    || local.scope.is_some()
                    || local.argument.is_some())
        };
        let dead_after = |defined: &dyn Fn(&Place) -> bool, after: &Slots, sp: TextRange| {
            let slot = self
                .modes
                .keys()
                .filter(named)
                .find(|slot| defined(slot) && !after.contains(*slot))?;
            let message = match g.name(&Place(slot.0, vec![])) {
                Some(name) if slot.1.is_empty() => format!("view `{name}` is never used"),
                _ => format!("{} holds a view that is never used", g.describe(slot)),
            };
            Some(error(sp, message).help("use it or remove the borrow"))
        };
        for (i, b) in g.blocks.iter().enumerate() {
            for (j, (action, sp)) in b.steps.iter().enumerate() {
                let after = &points[i][j + 1];
                let found = match action {
                    Action::Assign { dst, rhs, .. } if !matches!(rhs, Rhs::Uninit) => {
                        dead_after(&|slot| dst.contains(slot), after, *sp)
                    }
                    Action::Unpack { fields, .. } => dead_after(
                        &|slot| fields.iter().any(|f| f.binding == slot.0),
                        after,
                        *sp,
                    ),
                    _ => None,
                };
                if found.is_some() {
                    return found;
                }
            }
        }
        None
    }
}
