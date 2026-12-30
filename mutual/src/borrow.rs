//! Slot liveness runs backwards. Origins and holes run forwards on the same CFG.
//! A reborrow carries its ancestors' permissions, but a parent cannot act for its child.
use crate::cfg::{
    Action, Exit, Graph, Input, Operand, Place, PrefixOrigin, Projection, Rhs, ScopeRole,
};
use crate::summary::{Entry, Origin, Summaries, Summary};
use crate::{Diagnostic, DiagnosticKind};
use infer::{Checked, Grade, InferredType, Mode};
use std::collections::{BTreeMap, BTreeSet, VecDeque};
use syntax::TextRange;

pub(crate) type Slots = BTreeSet<Place>;
type Loans = BTreeSet<Loan>;
pub(crate) type Origins = BTreeMap<Place, Loans>;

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
            scope: None,
            ancestors,
            opaque: parent.is_some_and(|l| l.opaque),
        }
    }

    fn span(&self) -> TextRange {
        TextRange::new(self.site.offset.into(), self.end.into())
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Access {
    Read,
    Write,
    Move,
    Drop,
}

impl Access {
    fn verb(self) -> &'static str {
        match self {
            Self::Read => "read",
            Self::Write => "write",
            Self::Move => "move",
            Self::Drop => "drop",
        }
    }
}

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

fn successors(exit: &Exit) -> Vec<usize> {
    match exit {
        Exit::Goto(i) => vec![*i],
        Exit::If(_, a, b)
        | Exit::Next {
            body: a,
            exhausted: b,
            ..
        } => vec![*a, *b],
        _ => vec![],
    }
}

struct Layout<'a> {
    graph: &'a Graph,
    types: &'a Checked,
    #[cfg(debug_assertions)]
    initialized_operands: bool,
    modes: BTreeMap<Place, Mode>,
    nested: BTreeMap<Place, Mode>,
    saved: Slots,
    linear_targets: Slots,
    summaries: &'a Summaries,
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
        for next in successors(exit) {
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
            for next in successors(&b.exit.as_ref().unwrap().0) {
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

    fn name(&self, p: &Place) -> String {
        let mut name = self.graph.locals[p.0 as usize]
            .name
            .clone()
            .unwrap_or_else(|| "temporary".into());
        let mut prefix = Place(p.0, vec![]);
        for proj in &p.1 {
            prefix.1.push(*proj);
            match proj {
                Projection::Deref => name.insert(0, '*'),
                Projection::Index { .. } => name.push_str("[*]"),
                Projection::Field(i) => {
                    if name.starts_with('*') {
                        name = format!("({name})");
                    }
                    name.push('.');
                    if let Some(label) = self.graph.field_names.get(&prefix) {
                        name.push_str(label);
                    } else {
                        name.push_str(&i.to_string());
                    }
                }
            }
        }
        name
    }
}

#[derive(Default, Clone)]
struct State {
    #[cfg(debug_assertions)]
    unreachable: bool,
    origins: Origins,
    invalid: Slots,
    holes: BTreeMap<Place, TextRange>,
    // A linear store needs a hole on every incoming path.
    definite: Slots,
}

impl State {
    fn join(&mut self, other: &Self) -> bool {
        let sizes = (self.origins.len(), self.holes.len(), self.definite.len());
        let count = self.invalid.len();
        self.invalid.extend(other.invalid.iter().cloned());
        let mut changed = count != self.invalid.len();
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
                for (_, children) in self.origins.iter().filter(|(p, _)| covers(&loan.target, p)) {
                    queue.extend(children);
                }
            }
        }
        found
    }

    fn access(
        &mut self,
        layout: &Layout,
        p: &Place,
        access: Access,
        live: &Slots,
        sp: TextRange,
    ) -> Result<(), Diagnostic> {
        if let Some(slot) = self
            .invalid
            .iter()
            .find(|slot| access != Access::Drop && slot.overlaps(p))
        {
            return Err(error(
                sp,
                format!(
                    "view `{}` was invalidated by a later use of its owner",
                    layout.name(slot)
                ),
            ));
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
        let write = access != Access::Read;
        let verb = access.verb();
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
        let loans: Vec<_> = live
            .iter()
            .chain(scope_loans)
            .filter(|slot| access != Access::Drop || slot.0 != layout.graph.result)
            .flat_map(|slot| self.reachable(self.origins.get(slot).into_iter().flatten()))
            .collect();
        // A moved view keeps pointing where its reborrows point, so the two would alias.
        if access == Access::Move {
            let moved: BTreeSet<&Site> = self
                .origins
                .iter()
                .filter(|(slot, _)| p.contains(slot))
                .flat_map(|(_, held)| held.iter().map(|loan| &loan.site))
                .collect();
            if let Some(loan) = loans
                .iter()
                .find(|loan| loan.ancestors.iter().any(|site| moved.contains(site)))
            {
                let mut d = error(
                    sp,
                    format!("cannot move `{}` while it is reborrowed", layout.name(p)),
                );
                d.related = Some((loan.span(), "reborrow created here"));
                return Err(d);
            }
        }
        let mut invalid = Slots::new();
        for ((target, via), through_prefix) in accesses {
            if access != Access::Read && via.is_some_and(|l| !l.exclusive) {
                return Err(error(sp, format!("cannot {verb} out of a shared view")));
            }
            let conflicts = |loan: &Loan| {
                (write || loan.exclusive)
                    && storage_overlaps(&target, &loan.target)
                    && !via.is_some_and(|l| l.site == loan.site || l.ancestors.contains(&loan.site))
            };
            // Only session owners can outlive the submission. Local escapes are checked at Return.
            if layout.graph.locals[target.0 as usize].saved {
                invalid.extend(
                    layout
                        .saved
                        .difference(live)
                        .filter(|slot| {
                            self.origins.get(*slot).is_some_and(|origins| {
                                self.reachable(origins.iter()).into_iter().any(conflicts)
                            })
                        })
                        .cloned(),
                );
            }
            for &loan in &loans {
                // Following a guarded or pending view slot reads the slot, even for a write to its referent.
                if through_prefix && matches!(loan.scope, Some(ScopeRole::DerefPrefix(_))) {
                    continue;
                }
                if conflicts(loan) {
                    let (message, related) = match loan.scope {
                        Some(
                            ScopeRole::GuardSubject | ScopeRole::DerefPrefix(PrefixOrigin::Guard),
                        ) => (
                            "cannot move or modify the match subject in a guard".to_owned(),
                            "match subject is shared during its guard",
                        ),
                        Some(ScopeRole::DerefPrefix(PrefixOrigin::PendingArgument)) => (
                            format!(
                                "cannot {verb} `{}` while a pending argument borrows through it",
                                layout.name(p)
                            ),
                            "borrowed at the call",
                        ),
                        _ => (
                            format!("cannot {verb} `{}` while it is borrowed", layout.name(p)),
                            "borrow created here",
                        ),
                    };
                    let mut d = error(sp, message);
                    d.related = Some((loan.span(), related));
                    return Err(d);
                }
            }
        }
        for slot in invalid {
            self.origins.remove(&slot);
            self.invalid.insert(slot);
        }
        Ok(())
    }

    fn refill_error(layout: &Layout, p: &Place, sp: TextRange, at: TextRange) -> Diagnostic {
        let mut d = error(
            sp,
            format!(
                "`{}` must be refilled before this use or the view's last use",
                layout.name(p)
            ),
        );
        d.related = Some((at, "value moved here"));
        d
    }

    fn check_holes(
        &self,
        layout: &Layout,
        live: Option<&Slots>,
        sp: TextRange,
    ) -> Result<(), Diagnostic> {
        for (hole, at) in &self.holes {
            if live.is_none_or(|slots| !slots.contains(&split(hole).unwrap().0)) {
                return Err(Self::refill_error(layout, hole, sp, *at));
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
            return Err(Self::refill_error(layout, hole, sp, *at));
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

    // Loans for one result view slot from the callee's `ret`: each origin is the argument place
    // followed by the slot's relative path, resolved through the argument's own origins.
    fn returned<'a>(
        &self,
        origins: impl Iterator<Item = &'a Origin>,
        args: &[Operand],
        slot: &Place,
        mode: Mode,
        sp: TextRange,
    ) -> Option<Loans> {
        let mut loans = Loans::new();
        for origin in origins {
            for (target, via) in self.targets(&origin.in_caller(args)?) {
                let mut loan = Loan::new(slot, target, mode, Some(via?), sp);
                loan.opaque |= origin.opaque;
                loans.insert(loan);
            }
        }
        Some(loans)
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
        for (i, v) in rhs.operands().enumerate() {
            #[cfg(debug_assertions)]
            layout.verify_operand(v, live);
            let Some(p) = place(v) else { continue };

            self.initialized(layout, v.1, |hole| p.overlaps(hole))?;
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
                let inside_linear = |place: &Place| {
                    layout
                        .linear_targets
                        .iter()
                        .any(|root| root != place && covers(root, place))
                };
                if inside_linear(p)
                    || self.targets(p).iter().any(|(target, via)| {
                        if inside_linear(target) {
                            return true;
                        }
                        // A call result can point to an unknown field of its source.
                        via.is_some_and(|l| l.opaque)
                            && layout.linear_targets.contains(target)
                            && layout
                                .storage_type(target)
                                .zip(layout.storage_type(p))
                                .is_none_or(|(root, moved)| root != moved)
                    })
                {
                    return Err(error(v.1, "cannot move a field out of a linear value"));
                }
                self.holes.insert(p.clone(), v.1);
                self.definite.insert(p.clone());
            }
            match rhs {
                Rhs::Call(..) | Rhs::Print(_) => self.call_access(layout, p, live, v.1)?,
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
        if let Rhs::Closure(_, ids) = rhs {
            for id in ids {
                self.access(layout, &Place(*id, vec![]), Access::Read, live, sp)?;
            }
        }
        let borrow = match rhs {
            Rhs::Borrow(mode, p) => {
                self.initialized(layout, sp, |hole| p.overlaps(hole))?;
                Some((*mode, p))
            }
            Rhs::Freeze(p) => {
                self.initialized(layout, sp, |hole| storage_overlaps(p, hole))?;
                Some((Mode::Shared, p))
            }
            _ => None,
        };
        if let Some((mode, p)) = borrow {
            self.access(
                layout,
                p,
                if mode == Mode::Mut {
                    Access::Write
                } else {
                    Access::Read
                },
                live,
                sp,
            )?;
            for (target, parent) in self.targets(p) {
                let mut loan = Loan::new(dst, target, mode, parent, sp);
                loan.scope = layout.graph.locals[dst.0 as usize].scope;
                result.entry(dst.clone()).or_default().insert(loan);
            }
        }
        if let Rhs::Call(callee, xs) = rhs {
            let summary = match callee.0 {
                Input::Function(id) => match layout.summaries.get(id) {
                    Entry::Private(summary) => Some(summary),
                    Entry::Public => None,
                    Entry::Pending => {
                        debug_assert!(false, "callee {id} checked before its summary");
                        None
                    }
                },
                _ => None,
            };
            for (slot, mode) in &layout.modes {
                if !dst.contains(slot) {
                    continue;
                }
                let key = &slot.1[dst.1.len()..];
                let loans = summary
                    .and_then(|summary| summary.origins(key))
                    .and_then(|origins| {
                        let loans = self.returned(origins, xs, slot, *mode, sp);
                        debug_assert!(loans.is_some(), "could not resolve a static result origin");
                        loans
                    })
                    .unwrap_or_else(|| {
                        args.iter()
                            .map(|parent| {
                                let target = parent.target.clone();
                                let mut loan = Loan::new(slot, target, *mode, Some(parent), sp);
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
                    result.entry(slot.clone()).or_default().extend(loans);
                }
            }
        }
        for p in moved {
            self.origins.retain(|k, _| !covers(p, k));
        }
        if through_view && grade == Grade::Linear && !self.definite.contains(dst) {
            return Err(error(sp, "cannot overwrite a linear value through a view"));
        }
        if borrow.is_some() || matches!(rhs, Rhs::Call(..)) {
            // Two live generations of one site must not grant each other authority on a back edge.
            let surviving = self.reachable(
                after
                    .iter()
                    .filter(|p| !dst.contains(p))
                    .filter_map(|p| self.origins.get(p))
                    .flatten(),
            );
            for new in result.values().flatten() {
                if let Some(old) = surviving.iter().find(|old| {
                    (new.exclusive || old.exclusive)
                        && storage_overlaps(&new.target, &old.target)
                        && (old.site == new.site || old.ancestors.contains(&new.site))
                }) {
                    let mut d = error(sp, "cannot renew a borrow while its previous loan is live");
                    d.related = Some((old.span(), "previous loan created here"));
                    return Err(d);
                }
            }
        }
        for (hole, at) in &self.holes {
            if dst.overlaps(hole) && !(covers(dst, hole) && split(dst).is_some()) {
                return Err(Self::refill_error(layout, hole, sp, *at));
            }
        }
        self.holes.retain(|p, _| !dst.contains(p));
        self.definite.retain(|p| !dst.contains(p));
        self.origins.retain(|p, _| !covers(dst, p));
        self.invalid.retain(|p| !covers(dst, p));
        self.origins.extend(result);
        #[cfg(debug_assertions)]
        if matches!(rhs, Rhs::Call(..))
            && layout
                .nested
                .keys()
                .any(|slot| dst.contains(slot) && self.targets(&deref(slot)).is_empty())
        {
            self.unreachable = true;
        }
        self.access(layout, dst, Access::Write, after, sp)
    }
}

/// The borrow facts that outlive one checked graph.
pub(crate) struct Outcome {
    /// Loans held by saved slots after the graph returns.
    pub origins: Origins,
    pub invalid: Slots,
    pub summary: Summary,
}

pub(crate) struct CheckInput<'a> {
    pub types: &'a Checked,
    pub graph: &'a Graph,
    pub origins: Origins,
    pub invalid: Slots,
    pub summaries: &'a Summaries,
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
            if id < g.result && !l.saved {
                parameters.insert(slot.clone(), info.mode);
            }
            if info.grade == Grade::Linear {
                linear_targets.insert(deref(&slot));
            }
            if let Some(i) = slot.1.iter().rposition(|p| *p == Projection::Deref) {
                // Referents arrive parent first. A shared parent limits every nested call access.
                let parent = Place(id, slot.1[..i].to_vec());
                let mode = match nested.get(&parent).or_else(|| modes.get(&parent)) {
                    Some(Mode::Shared) => Mode::Shared,
                    _ => info.mode,
                };
                nested.insert(slot, mode);
            } else {
                modes.insert(slot, info.mode);
            }
        }
    }
    if modes.is_empty() {
        return Ok(Outcome {
            origins: Origins::new(),
            invalid: Slots::new(),
            summary: Summary::bottom(),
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
        summaries,
    };
    let points = layout.liveness();
    let mut state = State {
        origins: initial,
        invalid,
        ..State::default()
    };
    for (slot, mode) in parameters {
        let loan = Loan::new(&slot, deref(&slot), mode, None, g.entry_span);
        state.origins.entry(slot).or_default().insert(loan);
    }
    let mut entries = BTreeMap::from([(0, state)]);
    let mut queue = VecDeque::from([0]);
    let mut returned = State::default();
    let mut results = Origins::new();
    while let Some(i) = queue.pop_front() {
        let mut s = entries[&i].clone();
        let b = &g.blocks[i];
        for (j, (a, sp)) in b.steps.iter().enumerate() {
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
            s.check_holes(&layout, Some(after), *sp)?;
        }
        let (exit, sp) = b.exit.as_ref().unwrap();
        if let Exit::Return(v) | Exit::If(v, ..) = exit {
            #[cfg(debug_assertions)]
            layout.verify_operand(v, points[i].last().unwrap());
            if let Some(p) = place(v) {
                s.initialized(&layout, *sp, |hole| p.overlaps(hole))?;
                s.access(&layout, p, Access::Read, points[i].last().unwrap(), v.1)?;
            }
        }
        if matches!(exit, Exit::Return(_)) {
            s.check_holes(&layout, None, *sp)?;
            for (slot, loans) in &s.origins {
                if slot.0 != g.result && !layout.saved.contains(slot) {
                    continue;
                }
                if let Some(l) = s.reachable(loans.iter()).into_iter().find(|l| {
                    !l.target.1.contains(&Projection::Deref) && !g.locals[l.target.0 as usize].saved
                }) {
                    let mut d = error(*sp, "returns a view of a local");
                    d.related = Some((l.span(), "borrow created here"));
                    return Err(d);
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
        for next in successors(exit) {
            s.check_holes(&layout, Some(&points[next][0]), *sp)?;
            if let Some(prev) = entries.get_mut(&next) {
                if !prev.join(&s) {
                    continue;
                }
            } else {
                entries.insert(next, s.clone());
            }
            queue.push_back(next);
        }
    }
    let result_slots = layout.modes.keys().filter(|slot| slot.0 == g.result);
    Ok(Outcome {
        origins: returned.origins,
        invalid: returned.invalid,
        summary: Summary::from_returns(g, result_slots, &results),
    })
}
