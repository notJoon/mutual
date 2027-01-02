//! Slot liveness runs backwards. Origins and holes run forwards on the same CFG.
//! A reborrow carries its ancestors' permissions, but a parent cannot act for its child.
//!
//! A call to a callee with a known summary accesses only its footprint. An argument view formed
//! for such a call checks and holds only the `use` paths of its parameter, each in its own mode
//! (the loan's extent), so sibling arguments and later argument evaluation conflict with it only
//! there. The result views are formed at the call at the `ret` origins, as `&p` or `&mut p`
//! written there would be. Every access is recorded at the places it resolves to for the `use`
//! summary of the checked function (see [`crate::summary`]), and a view the body binds to a name
//! must be read somewhere, so a call never skips the formation check of a view its caller would
//! drop.
use crate::cfg::{
    Action, Exit, Graph, Id, Input, Operand, Place, PrefixOrigin, Projection, Rhs, ScopeRole,
};
use crate::ownership::CallEntries;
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
pub(crate) type Invalid = BTreeMap<Place, (TextRange, String)>;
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

struct Layout<'a> {
    graph: &'a Graph,
    types: &'a Checked,
    #[cfg(debug_assertions)]
    initialized_operands: bool,
    modes: BTreeMap<Place, Mode>,
    nested: BTreeMap<Place, Mode>,
    parameters: BTreeMap<Place, Mode>,
    uses: RefCell<Uses>,
    saved: Slots,
    linear_targets: Slots,
    summaries: &'a Summaries,
    // Owner storage unavailable at the entry of each footprint call.
    calls: &'a CallEntries,
    // The block and step being checked, where a search for the next use of a view starts.
    at: Cell<(usize, usize)>,
}

impl Layout<'_> {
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

    fn liveness(&self) -> Vec<Vec<Slots>> {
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

#[derive(Default, Clone)]
struct State {
    #[cfg(debug_assertions)]
    unreachable: bool,
    origins: Origins,
    invalid: Invalid,
    holes: BTreeMap<Place, TextRange>,
    // A linear store needs a hole on every incoming path.
    definite: Slots,
    // Sites whose loans may have come around a loop since they were created. Only messages use it.
    carried: BTreeSet<Site>,
}

impl State {
    fn join(&mut self, other: &Self) -> bool {
        let sizes = (self.origins.len(), self.holes.len(), self.definite.len());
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
        for (p, sp) in &other.holes {
            self.holes.entry(p.clone()).or_insert(*sp);
        }
        self.definite.retain(|p| other.definite.contains(p));
        changed || sizes != (self.origins.len(), self.holes.len(), self.definite.len())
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
                    || !layout.initialized_operands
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
        at: TextRange,
    ) -> Diagnostic {
        let mut d = error(
            sp,
            format!(
                "value moved out of {} is not put back{message}",
                layout.graph.describe(p)
            ),
        )
        .note(at, "value moved out here");
        if let Some(name) = layout.graph.name(p) {
            d = d.help(format!("assign `{name} := ...` on every path"));
        }
        d
    }

    /// Requires every hole to be refilled before its view dies (`live`) or the function returns.
    fn check_holes(
        &self,
        layout: &Layout,
        live: Option<&Slots>,
        message: &str,
        sp: TextRange,
    ) -> Result<(), Diagnostic> {
        for (hole, at) in &self.holes {
            if live.is_none_or(|slots| !slots.contains(&split(hole).unwrap().0)) {
                return Err(Self::refill_error(layout, hole, message, sp, *at));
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
        if let Some((hole, at)) = self.holes.iter().find(|(hole, _)| overlaps(hole)) {
            return Err(Self::refill_error(layout, hole, BEFORE_USE, sp, *at));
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
                self.unreachable
                    || !layout.initialized_operands
                    || !layout.modes.contains_key(slot)
                    || !loans.is_empty(),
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

    /// Accesses what a footprint call reaches behind the view slots of the operand `p` passed
    /// for `param`: each `use` place in its own mode, so a `Read` path of a `&mut` slot is only
    /// read.
    fn footprint_access(
        &mut self,
        layout: &Layout,
        (known, param): (&Known, Id),
        p: &Place,
        live: &Slots,
        sp: TextRange,
    ) -> Result<(), Diagnostic> {
        for (place, reach) in known.places(param, p, false) {
            let access = match reach {
                Reach::Use(UseMode::Read) => Access::Read,
                Reach::Use(UseMode::Write) => Access::Write,
                Reach::Ret => continue,
            };
            self.access(layout, &place, access, live, sp)?;
        }
        Ok(())
    }

    /// Requires the storage an entry place of a footprint call resolves to, and the view slots
    /// passed on the way, to be initialized at the call: neither moved by its owner (the call's
    /// `dead` state) nor moved through a view (`holes`). `argument` is the operand passed, whose
    /// own storage the operand transfer already checked.
    fn entry_initialized(
        &self,
        layout: &Layout,
        argument: &Place,
        place: &Place,
        sp: TextRange,
    ) -> Result<(), Diagnostic> {
        let skip = argument.deref_prefixes().count() + 1;
        for p in place.deref_prefixes().skip(skip).chain([place.clone()]) {
            for (target, _) in self.targets(&p) {
                layout
                    .calls
                    .initialized(layout.at.get(), layout.graph, &target, sp)?;
                self.initialized(layout, sp, |hole| {
                    self.targets(hole)
                        .iter()
                        .any(|(h, _)| storage_overlaps(h, &target))
                })?;
            }
        }
        Ok(())
    }

    /// Checks the entry of a footprint call once every argument has been evaluated: each place
    /// the callee uses or returns behind an argument must be initialized.
    fn call_entry(&self, layout: &Layout, call: &CallSite) -> Result<(), Diagnostic> {
        let Some(known) = call.known else {
            return Ok(());
        };
        for (i, arg) in call.args.iter().enumerate() {
            let Some(p) = place(arg) else { continue };
            for (entry, _) in known.places(i as Id, p, false) {
                self.entry_initialized(layout, p, &entry, arg.1)?;
            }
        }
        Ok(())
    }

    // Loans for one result view slot from the callee's `ret`: each origin is formed at the call
    // in the result mode and resolved through the argument's own origins.
    fn returned<'a>(
        &mut self,
        layout: &Layout,
        call: &CallSite,
        origins: impl Iterator<Item = &'a Origin>,
        slot: &Place,
        mode: Mode,
        surviving: &Slots,
    ) -> Result<Option<Loans>, Diagnostic> {
        let mut loans = Loans::new();
        for origin in origins {
            let Some(place) = origin.in_caller(call.args) else {
                return Ok(None);
            };
            self.access(layout, &place, Access::Borrow(mode), surviving, call.sp)?;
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

    /// Loans of the result view slots under `dst`: formed at the callee's `ret` origins when its
    /// summary is known, else opaque loans on every loan `args` the arguments hold. Slots the
    /// call never fills get no loan.
    fn call_results(
        &mut self,
        layout: &Layout,
        call: &CallSite,
        dst: &Place,
        after: &Slots,
        args: &Loans,
    ) -> Result<Origins, Diagnostic> {
        let mut result = Origins::new();
        let surviving: Slots = after.iter().filter(|p| !dst.contains(p)).cloned().collect();
        for (slot, mode) in &layout.modes {
            if !dst.contains(slot) {
                continue;
            }
            let key = &slot.1[dst.1.len()..];
            let loans = match call.known {
                Some(known) => {
                    let origins = known.origins(key);
                    let loans = self.returned(layout, call, origins, slot, *mode, &surviving)?;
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
                result.insert(slot.clone(), loans);
            }
        }
        Self::distinct_results(layout, &result, after, call.sp)?;
        Ok(result)
    }

    /// Rejects two result components of one call whose loans conflict while either outlives the
    /// call, as forming the second view inline would.
    fn distinct_results(
        layout: &Layout,
        result: &Origins,
        after: &Slots,
        sp: TextRange,
    ) -> Result<(), Diagnostic> {
        let components: Vec<_> = result.iter().collect();
        for (idx, (slot_a, loans_a)) in components.iter().enumerate() {
            for (slot_b, loans_b) in &components[idx + 1..] {
                if !after.contains(*slot_a) && !after.contains(*slot_b) {
                    continue;
                }
                for loan_a in *loans_a {
                    if loans_b.iter().any(|loan_b| loan_a.conflicts_loan(loan_b)) {
                        let mode = if loan_a.exclusive {
                            Mode::Mut
                        } else {
                            Mode::Shared
                        };
                        let action =
                            Access::Borrow(mode).action(&layout.graph.describe(&loan_a.target));
                        return Err(error(sp, format!("cannot {action} while it is borrowed")));
                    }
                }
            }
        }
        Ok(())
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
                match argument {
                    Some((known, param)) => {
                        for prefix in p.deref_prefixes() {
                            self.initialized(layout, sp, |hole| storage_overlaps(&prefix, hole))?;
                        }
                        for (place, _) in known.places(param, p, true) {
                            self.initialized(layout, sp, |hole| place.overlaps(hole))?;
                        }
                    }
                    None => self.initialized(layout, sp, |hole| p.overlaps(hole))?,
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

    fn assign(
        &mut self,
        layout: &Layout,
        dst: &Place,
        rhs: &Rhs,
        (live, after): (&Slots, &Slots),
        grade: Grade,
        sp: TextRange,
    ) -> Result<(), Diagnostic> {
        let mut result = Origins::new();
        let through_view = dst.1.contains(&Projection::Deref);
        let mut moved = Vec::new();
        let mut args = Loans::new();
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
        for (i, v) in rhs.operands().enumerate() {
            #[cfg(debug_assertions)]
            layout.verify_operand(v, live);
            let Some(p) = place(v) else { continue };

            // The callee operand comes first, so argument `i` is parameter `i - 1`. Holes behind
            // the views of a footprint argument are checked at the call's entry places.
            let parameter = call
                .as_ref()
                .and_then(|call| call.known)
                .zip(i.checked_sub(1))
                .map(|(known, param)| (known, param as Id));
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
            if through_view && !value.is_empty() {
                return Err(error(sp, "cannot store a view through a view"));
            }
            if moving {
                moved.push(p);
            }
            if moving && p.1.contains(&Projection::Deref) {
                self.move_hole(layout, p, v.1)?;
            }
            match (rhs, parameter) {
                (Rhs::Call(..), Some(parameter)) => {
                    self.footprint_access(layout, parameter, p, live, v.1)?;
                }
                (Rhs::Call(..) | Rhs::Print(_), None) => self.call_access(layout, p, live, v.1)?,
                _ => {}
            }
            for (slot, loans) in value {
                let mut out = dst.clone();
                match rhs {
                    Rhs::Make(..) => out.1.push(Projection::Field(i)),
                    Rhs::Use(_) => {}
                    Rhs::Call(..) => {
                        args.extend(self.reachable(loans.iter()).into_iter().cloned());
                        continue;
                    }
                    _ => continue,
                }
                out.1.extend(slot.1);
                result.insert(out, loans);
            }
        }
        if let Some(call) = &call {
            self.call_entry(layout, call)?;
        }
        if let Rhs::Closure(_, ids) = rhs {
            for id in ids {
                self.access(layout, &Place(*id, vec![]), Access::Read, live, sp)?;
            }
        }
        let borrow = matches!(rhs, Rhs::Borrow(..) | Rhs::Freeze(_));
        if borrow {
            result.extend(self.form_view(layout, dst, rhs, live, sp)?);
        }
        // A conflict found while forming the result views reports the holder's next use after
        // this call, not the call's own argument.
        let (block, step) = layout.at.get();
        layout.at.set((block, step + 1));
        if let Some(call) = &call {
            result.extend(self.call_results(layout, call, dst, after, &args)?);
        }
        for p in moved {
            self.origins.retain(|k, _| !covers(p, k));
        }
        if through_view && grade == Grade::Linear && !self.definite.contains(dst) {
            return Err(error(sp, "cannot overwrite a linear value through a view"));
        }
        if borrow || call.is_some() {
            self.renewal(dst, &result, after, sp)?;
        }
        for (hole, at) in &self.holes {
            if dst.overlaps(hole) && !(covers(dst, hole) && split(dst).is_some()) {
                return Err(Self::refill_error(layout, hole, BEFORE_USE, sp, *at));
            }
        }
        self.holes.retain(|p, _| !dst.contains(p));
        self.definite.retain(|p| !dst.contains(p));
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
            return Err(error(sp, message).help(crate::ownership::LINEAR_FIELD_HELP));
        }
        self.holes.insert(p.clone(), sp);
        self.definite.insert(p.clone());
        Ok(())
    }
}

/// One call being checked: the callee's known summary, its argument operands, and its span.
struct CallSite<'a> {
    known: Option<&'a Known>,
    args: &'a [Operand],
    sp: TextRange,
}

/// Whether the graph reads local `id`: as an operand, through a dereference, as the source of
/// a borrow, as a closure capture, or by unpacking it into at least one binding.
fn reads(g: &Graph, id: Id) -> bool {
    let of = |p: &Place| p.0 == id;
    g.blocks.iter().any(|b| {
        let in_steps = b.steps.iter().any(|(a, _)| match a {
            Action::Assign { dst, rhs, .. } => {
                (of(dst) && dst.1.contains(&Projection::Deref))
                    || rhs.operands().filter_map(place).any(of)
                    || match rhs {
                        Rhs::Borrow(_, src) => of(src),
                        Rhs::Closure(_, ids) => ids.contains(&id),
                        _ => false,
                    }
            }
            Action::Unpack { root, fields } => *root == id && !fields.is_empty(),
            _ => false,
        });
        in_steps
            || match &b.exit.as_ref().unwrap().0 {
                Exit::If(v, ..) | Exit::Return(v) => place(v).is_some_and(of),
                _ => false,
            }
    })
}

/// The span where local `id` is bound.
fn definition(g: &Graph, id: Id) -> TextRange {
    let mut steps = g.blocks.iter().flat_map(|b| &b.steps);
    let bound = steps.find_map(|(a, sp)| match a {
        Action::Assign { dst, .. } if dst.0 == id && dst.1.is_empty() => Some(*sp),
        Action::Unpack { fields, .. } if fields.iter().any(|f| f.binding == id) => Some(*sp),
        _ => None,
    });
    let item = g
        .blocks
        .iter()
        .find_map(|b| match b.exit.as_ref().unwrap() {
            (Exit::Next { item, .. }, sp) if *item == id => Some(*sp),
            _ => None,
        });
    bound.or(item).unwrap_or(g.entry_span)
}

/// Reports a named local bound in the body that holds a view and is never read. A bound view must
/// be used, so the accesses the summary records and the formation checks a call performs cover
/// every view the body names. Views discarded with `_` or in an expression statement, parameters,
/// saved REPL bindings, and the temporaries lowering introduces for arguments and scoped loans are
/// exempt.
fn unused_view(layout: &Layout) -> Option<Diagnostic> {
    let g = layout.graph;
    for (id, local) in g.locals.iter().enumerate().skip(g.result as usize + 1) {
        let id = id as Id;
        let Some(name) = &local.name else { continue };
        if local.hidden || local.saved || local.scope.is_some() || local.argument.is_some() {
            continue;
        }
        if reads(g, id) {
            continue;
        }
        let whole = Place(id, vec![]);
        let holds = layout.modes.keys().chain(layout.nested.keys());
        let message = match holds.filter(|slot| slot.0 == id).min() {
            None => continue,
            Some(slot) if *slot == whole => format!("view `{name}` is never used"),
            Some(_) => format!("`{name}` holds a view that is never used"),
        };
        let d = error(definition(g, id), message).help("use it or remove the borrow");
        return Some(d);
    }
    None
}

/// The borrow facts that outlive one checked graph.
pub(crate) struct Outcome {
    /// Loans held by saved slots after the graph returns.
    pub origins: Origins,
    pub invalid: Invalid,
    pub summary: Summary,
    /// A view the body binds and never uses. Reported after the flow errors of both checkers.
    pub unused: Option<Diagnostic>,
}

pub(crate) struct CheckInput<'a> {
    pub types: &'a Checked,
    pub graph: &'a Graph,
    pub origins: Origins,
    pub invalid: Invalid,
    pub summaries: &'a Summaries,
    pub calls: &'a CallEntries,
    #[cfg(debug_assertions)]
    pub initialized_operands: bool,
}

pub(crate) fn check(input: CheckInput) -> Result<Outcome, Diagnostic> {
    let CheckInput {
        types,
        graph: g,
        origins: initial,
        invalid,
        summaries,
        calls,
        #[cfg(debug_assertions)]
        initialized_operands,
    } = input;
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
                // Referents arrive parent first. A shared parent limits every nested call access.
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
    if modes.is_empty() {
        return Ok(Outcome {
            origins: Origins::new(),
            invalid: Invalid::new(),
            summary: Summary::bottom(),
            unused: None,
        });
    }
    let saved = modes
        .keys()
        .filter(|p| g.locals[p.0 as usize].saved)
        .cloned()
        .collect();
    let layout = Layout {
        graph: g,
        types,
        #[cfg(debug_assertions)]
        initialized_operands,
        modes,
        saved,
        linear_targets,
        nested,
        parameters,
        uses: RefCell::new(Uses::new()),
        summaries,
        calls,
        at: Cell::new((0, 0)),
    };
    let points = layout.liveness();
    let back = g.back_edges();
    let mut state = State {
        origins: initial,
        invalid,
        ..State::default()
    };
    for (slot, &mode) in &layout.parameters {
        let loan = Loan::new(slot, deref(slot), mode, None, g.entry_span);
        state.origins.entry(slot.clone()).or_default().insert(loan);
    }
    let mut entries = BTreeMap::from([(0, state)]);
    let mut queue = VecDeque::from([0]);
    let mut returned = State::default();
    let mut results = Origins::new();
    while let Some(i) = queue.pop_front() {
        let mut s = entries[&i].clone();
        let b = &g.blocks[i];
        for (j, (a, sp)) in b.steps.iter().enumerate() {
            layout.at.set((i, j));
            let live = &points[i][j];
            let after = &points[i][j + 1];
            match a {
                Action::Assign { dst, rhs, grade } => {
                    s.assign(&layout, dst, rhs, (live, after), *grade, *sp)?
                }
                Action::Unpack { root, fields } => {
                    let root = Place(*root, vec![]);
                    s.initialized(&layout, *sp, |hole| root.overlaps(hole))?;
                    s.access(&layout, &root, Access::Move, live, *sp)?;
                    for field in fields {
                        let path = field.path.iter().copied().map(Projection::Field).collect();
                        for (slot, loans) in s.value(&layout, &Place(root.0, path)) {
                            s.origins.insert(Place(field.binding, slot.1), loans);
                        }
                    }
                    s.origins.retain(|k, _| !covers(&root, k));
                }
                Action::Drop(id) | Action::DropRest(id) => {
                    let p = Place(*id, vec![]);
                    s.access(&layout, &p, Access::Drop, live, *sp)?;
                    s.origins.retain(|k, _| !covers(&p, k));
                }
                _ => {}
            }
            s.check_holes(&layout, Some(after), "", *sp)?;
        }
        let (exit, sp) = b.exit.as_ref().unwrap();
        layout.at.set((i, b.steps.len()));
        if let Exit::Return(v) | Exit::If(v, ..) = exit {
            #[cfg(debug_assertions)]
            layout.verify_operand(v, points[i].last().unwrap());
            if let Some(p) = place(v) {
                s.initialized(&layout, *sp, |hole| p.overlaps(hole))?;
                s.access(&layout, p, Access::Read, points[i].last().unwrap(), v.1)?;
            }
        }
        if matches!(exit, Exit::Return(_)) {
            s.check_holes(&layout, None, " before the function returns", *sp)?;
            for (slot, loans) in &s.origins {
                if slot.0 != g.result && !layout.saved.contains(slot) {
                    continue;
                }
                if let Some(l) = s.reachable(loans.iter()).into_iter().find(|l| {
                    !l.target.1.contains(&Projection::Deref) && !g.locals[l.target.0 as usize].saved
                }) {
                    let message = match g.name(&Place(l.target.0, vec![])) {
                        Some(name) => format!("returns a view of local `{name}`"),
                        None => "returns a view of a local".into(),
                    };
                    return Err(error(*sp, message).note(l.span(), "borrow created here"));
                }
            }
            for (slot, loans) in s.origins.iter().filter(|(slot, _)| slot.0 == g.result) {
                results
                    .entry(slot.clone())
                    .or_default()
                    .extend(loans.iter().cloned());
            }
            s.origins.retain(|p, _| {
                debug_assert!((p.0 as usize) < g.locals.len(), "origin slot outside graph");
                g.locals[p.0 as usize].saved
            });
            returned.join(&s);
        }
        for next in exit.successors() {
            // The path that skips a refill leaves at the end of the branch or loop.
            let join = crate::cfg::last_char(*sp);
            let message = " on every path";
            s.check_holes(&layout, Some(&points[next][0]), message, join)?;
            let around;
            let out = if back.contains(&(i, next)) {
                let mut state = s.clone();
                state
                    .carried
                    .extend(s.origins.values().flatten().map(|l| l.site.clone()));
                around = state;
                &around
            } else {
                &s
            };
            if let Some(prev) = entries.get_mut(&next) {
                if !prev.join(out) {
                    continue;
                }
            } else {
                entries.insert(next, out.clone());
            }
            queue.push_back(next);
        }
    }
    let result_slots = layout.modes.keys().filter(|slot| slot.0 == g.result);
    let uses = layout.uses.take();
    Ok(Outcome {
        origins: returned.origins,
        invalid: returned.invalid,
        summary: Summary::new(g, result_slots, &results, uses),
        unused: unused_view(&layout),
    })
}
