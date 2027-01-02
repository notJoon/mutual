//! Owner-side facts of the forward traversal in [`crate::flow`]: definite initialization, moves,
//! and linear consumption of owner places.
//!
//! `State` tracks two independent monotone maps across control-flow joins:
//! - `dead`: unavailable places, uninitialized or moved.
//!   Joins union unavailable paths, preferring uninitialized so possible uninitialized reads win.
//! - `live`: linear root locals still holding an unconsumed value and their origin span.
//!   Joins also union obligations: if only one branch consumes a linear local, the join keeps it
//!   in both `dead` (forbidding later reads) and `live` (forbidding scope exit without consumption).
//!
//! Whether a move happened on every incoming path or in an earlier loop iteration only shapes
//! the message. The traversal calls the transitions here before the loan transitions of the same
//! step, so a read of a moved owner place is reported before a conflict or a hole at the same
//! point.
use crate::cfg::{Graph, Id, Input, Operand, Place, Projection, Rhs, Transfer};
use crate::summary::Summaries;
use crate::{Diagnostic, DiagnosticKind};
use infer::Grade::{self, Linear};
use std::collections::{btree_map::Entry, BTreeMap};
use syntax::TextRange;

/// Why a place cannot be read. The same value describes an owner place moved or never assigned
/// (`State::dead`) and a place behind an exclusive view moved out through it (the loan
/// checker's holes).
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) struct Dead {
    /// Where the value was moved, or `None` when it was never assigned.
    pub site: Option<TextRange>,
    /// Some incoming path still holds the value.
    pub partial: bool,
    /// Every path that moved the value went around a loop since the move. Only the owner
    /// diagnostics read it; a hole's message does not mention the iteration.
    pub looped: bool,
}

impl Dead {
    /// A value moved at `site` on the current path.
    pub fn moved(site: TextRange) -> Self {
        Self {
            site: Some(site),
            partial: false,
            looped: false,
        }
    }

    /// A place declared without a value.
    pub fn unassigned() -> Self {
        Self {
            site: None,
            partial: false,
            looped: false,
        }
    }

    fn join(self, other: Self) -> Self {
        Self {
            site: if other.site.is_none() {
                None
            } else {
                self.site
            },
            partial: self.partial || other.partial,
            looped: self.looped && other.looped,
        }
    }
}

/// Unavailable places at one program point.
pub(crate) type DeadPlaces = BTreeMap<Place, Dead>;

/// Joins the unavailable places arriving along one more path into `dst` and reports whether
/// `dst` changed: places unavailable on only one side become partial, and a place keeps the
/// first move site seen unless some path never assigned it.
pub(crate) fn join_dead(dst: &mut DeadPlaces, src: &DeadPlaces) -> bool {
    let mut changed = false;
    for (k, &v) in src {
        let joined = match dst.get(k) {
            Some(&old) => old.join(v),
            None => Dead { partial: true, ..v },
        };
        changed |= dst.insert(k.clone(), joined) != Some(joined);
    }
    for (k, old) in dst.iter_mut() {
        if !old.partial && !src.contains_key(k) {
            old.partial = true;
            changed = true;
        }
    }
    changed
}

/// Marks every unavailable place as carried around a loop, for the state along a back edge.
pub(crate) fn around(dead: &mut DeadPlaces) {
    for v in dead.values_mut() {
        v.looped = true;
    }
}

/// Forgets that the unavailable places were carried around a loop, when the body they were
/// checked in ends.
pub(crate) fn forget_loops(dead: &mut DeadPlaces) {
    for v in dead.values_mut() {
        v.looped = false;
    }
}

/// A linear value that must be consumed: where it was created and the local that names it.
#[derive(Clone, Copy)]
pub(crate) struct Obligation {
    origin: TextRange,
    name: Id,
}

/// How a linear value is lost.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Loss {
    Scope,
    LoopExit,
    Overwrite,
}

/// How a drop action ends the lifetime of a local.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum DropKind {
    /// The local leaves its scope and its facts go with it.
    Scope,
    /// A consuming loop exits early and drops the elements it did not reach.
    LoopExit,
    /// A barrier that rejects an unconsumed linear value and keeps the facts.
    Check,
}

impl DropKind {
    /// Whether the facts about the local end with the drop.
    pub fn forgets(self) -> bool {
        self != Self::Check
    }
}

/// Owner facts at one program point. See the module documentation for the join rules.
#[derive(Clone, Default)]
pub(crate) struct State {
    dead: DeadPlaces,
    live: BTreeMap<Id, Obligation>,
}

impl State {
    /// Adds the obligation of every linear parameter of `g` at its entry.
    pub fn obligations(&mut self, g: &Graph) {
        for (id, l) in g.locals[..g.result as usize].iter().enumerate() {
            if !l.saved && l.grade == Linear {
                let value = Obligation {
                    origin: g.entry_span,
                    name: id as Id,
                };
                self.live.insert(id as Id, value);
            }
        }
    }

    /// Joins the facts arriving along one more path and reports whether anything changed. An
    /// obligation keeps the origin first seen.
    pub fn join(&mut self, other: &Self) -> bool {
        let mut changed = join_dead(&mut self.dead, &other.dead);
        for (&id, &value) in &other.live {
            if let Entry::Vacant(slot) = self.live.entry(id) {
                slot.insert(value);
                changed = true;
            }
        }
        changed
    }

    /// Marks the facts as carried around a back edge.
    pub fn around(&mut self) {
        around(&mut self.dead);
    }

    /// Forgets the loop markers when the body ends.
    pub fn forget_loops(&mut self) {
        forget_loops(&mut self.dead);
    }

    /// Forgets every fact about locals that `keep` rejects.
    pub fn retain(&mut self, keep: impl Fn(Id) -> bool) {
        self.dead.retain(|p, _| keep(p.0));
        self.live.retain(|id, _| keep(*id));
    }

    /// The unavailable places, for checking the storage a call enters through its views.
    pub fn dead(&self) -> &DeadPlaces {
        &self.dead
    }

    /// Rejects reading `p` when it is moved or never assigned.
    pub fn read(&self, g: &Graph, p: &Place, sp: TextRange) -> Result<(), Diagnostic> {
        access(g, &self.dead, p, sp, false)
    }

    fn activate(
        &mut self,
        g: &Graph,
        id: Id,
        carried: Option<Obligation>,
        span: TextRange,
    ) -> Result<(), Diagnostic> {
        if g.locals[id as usize].grade == Linear {
            // A temporary keeps the name of the binding it was moved from.
            let value = match carried {
                Some(value) if g.locals[id as usize].name.is_none() => value,
                Some(value) => Obligation { name: id, ..value },
                None => Obligation {
                    origin: span,
                    name: id,
                },
            };
            if let Some(old) = self.live.insert(id, value) {
                return Err(dropped(g, span, id, old, Loss::Overwrite));
            }
        }
        Ok(())
    }

    /// Reads or moves one operand. A move through a view leaves no owner fact: the loan checker
    /// tracks the hole relative to the exclusive view.
    pub fn operand(&mut self, g: &Graph, Operand(i, sp): &Operand) -> Result<(), Diagnostic> {
        let (Input::Read(p) | Input::Move(p)) = i else {
            return Ok(());
        };
        access(g, &self.dead, p, *sp, false)?;
        if matches!(i, Input::Read(_)) {
            return Ok(());
        }
        if let Some(index) =
            p.1.iter()
                .position(|proj| matches!(proj, Projection::Index { .. }))
        {
            let d = err(*sp, "cannot move a non-Copy value out of an indexed place");
            let array = Place(p.0, p.1[..index].to_vec());
            let Some(array) = g.name(&array) else {
                return Err(d);
            };
            let element = g.name(p).unwrap_or_else(|| format!("{array}[i]"));
            return Err(d.help(format!(
                "borrow it with `&{element}`, or consume the array with `for x in {array}` or `[x, y] = {array}`"
            )));
        }
        if p.1.contains(&Projection::Deref) {
            return Ok(());
        }
        if !p.1.is_empty() && g.locals[p.0 as usize].grade == Linear {
            let root = g.describe(&Place(p.0, vec![]));
            let message = format!("cannot move {} out of linear value {root}", g.describe(p));
            return Err(err(*sp, message).help(LINEAR_FIELD_HELP));
        }
        if p.1.is_empty() {
            self.live.remove(&p.0);
        }
        self.dead.insert(p.clone(), Dead::moved(*sp));
        Ok(())
    }

    /// The error for discarding the linear local `root` with `_`.
    pub fn discard(&self, g: &Graph, root: Id, span: TextRange) -> Diagnostic {
        let value = self.live.get(&root).copied().unwrap_or(Obligation {
            origin: span,
            name: root,
        });
        dropped(g, span, root, value, Loss::Scope)
    }

    /// Moves the whole of `root` out for a destructuring and returns its obligation, which the
    /// binding of the whole value inherits in [`State::bind`].
    pub fn unpack(
        &mut self,
        g: &Graph,
        root: Id,
        span: TextRange,
    ) -> Result<Option<Obligation>, Diagnostic> {
        let whole = self.live.get(&root).copied();
        self.operand(g, &Operand(Input::Move(Place(root, vec![])), span))?;
        Ok(whole)
    }

    /// Fills the bindings of a destructuring; the binding of the whole value carries `whole`.
    pub fn bind(
        &mut self,
        g: &Graph,
        fields: &[Transfer],
        whole: Option<Obligation>,
        span: TextRange,
    ) -> Result<(), Diagnostic> {
        for field in fields {
            let dst = field.binding;
            self.dead.remove(&Place(dst, vec![]));
            self.activate(g, dst, whole.filter(|_| field.path.is_empty()), span)?;
        }
        Ok(())
    }

    /// Ends the lifetime of `id` as `kind` says, rejecting an unconsumed linear value.
    pub fn drop(
        &mut self,
        g: &Graph,
        id: Id,
        kind: DropKind,
        span: TextRange,
    ) -> Result<(), Diagnostic> {
        if let Some(&value) = self.live.get(&id) {
            let loss = match kind {
                DropKind::LoopExit => Loss::LoopExit,
                DropKind::Scope | DropKind::Check => Loss::Scope,
            };
            return Err(dropped(g, span, id, value, loss));
        }
        if kind.forgets() {
            self.retain(|other| other != id);
        }
        Ok(())
    }

    /// The obligation an assignment moves from a whole linear local, read before the operands
    /// are consumed.
    pub fn carried(&self, rhs: &Rhs) -> Option<Obligation> {
        match rhs {
            Rhs::Use(Operand(Input::Move(Place(src, path)), _)) if path.is_empty() => {
                self.live.get(src).copied()
            }
            _ => None,
        }
    }

    /// Checks the owner place a `Borrow` or `Freeze` reads. An argument view of a footprint
    /// call reads only the views it is reached through; the call checks the places it enters
    /// once every argument is evaluated.
    pub fn source(
        &self,
        g: &Graph,
        summaries: &Summaries,
        dst: &Place,
        rhs: &Rhs,
        span: TextRange,
    ) -> Result<(), Diagnostic> {
        match rhs {
            Rhs::Borrow(_, src) if summaries.argument(g, dst).is_some() => src
                .deref_prefixes()
                .try_for_each(|prefix| access(g, &self.dead, &prefix, span, false)),
            Rhs::Borrow(_, src) | Rhs::Freeze(src) => access(g, &self.dead, src, span, false),
            _ => Ok(()),
        }
    }

    /// Stores into `dst`: a whole local takes over the obligation `carried` by the value, a
    /// projected place needs an assigned, unmoved owner, and a linear value cannot be
    /// overwritten. `Rhs::Uninit` declares `dst` without a value instead.
    pub fn store(
        &mut self,
        g: &Graph,
        dst: &Place,
        rhs: &Rhs,
        grade: Grade,
        carried: Option<Obligation>,
        span: TextRange,
    ) -> Result<(), Diagnostic> {
        if matches!(rhs, Rhs::Uninit) {
            self.dead.insert(dst.clone(), Dead::unassigned());
            return Ok(());
        }
        if dst.1.is_empty() {
            self.activate(g, dst.0, carried, span)?;
        } else {
            access(g, &self.dead, dst, span, true)?;
            if grade == Linear && !dst.1.contains(&Projection::Deref) {
                if let Some(&value) = self.live.get(&dst.0) {
                    return Err(dropped(g, span, dst.0, value, Loss::Overwrite));
                }
            }
        }
        self.dead.retain(|m, _| !dst.contains(m));
        Ok(())
    }

    /// Takes the next element of the consuming iterator `state` into `item` on the body path.
    /// The last element ends the iterator's obligation.
    pub fn next_item(
        &mut self,
        g: &Graph,
        state: Id,
        item: Id,
        len: usize,
        span: TextRange,
    ) -> Result<(), Diagnostic> {
        let elements = self.live.get(&state).copied();
        if len <= 1 {
            self.live.remove(&state);
        }
        self.dead.remove(&Place(item, vec![]));
        self.activate(g, item, elements, span)
    }

    /// Ends the consuming iterator `state` on the exhausted path.
    pub fn exhausted(&mut self, state: Id) {
        self.live.remove(&state);
    }
}

fn err(sp: TextRange, msg: impl Into<String>) -> Diagnostic {
    Diagnostic::new(DiagnosticKind::Ownership, sp, msg)
}

fn dropped(g: &Graph, sp: TextRange, id: Id, value: Obligation, loss: Loss) -> Diagnostic {
    let note = |d: Diagnostic| d.note(value.origin, "linear value originated here");
    if loss == Loss::LoopExit {
        return note(err(
            sp,
            "leaving the loop drops linear elements that were not consumed",
        ))
        .help("consume every element before leaving the loop, or iterate over a view `&a`");
    }
    let name = g.name(&Place(value.name, vec![]));
    let message = match &name {
        Some(name) => format!("linear value `{name}` is dropped without being consumed"),
        None => "linear value is dropped without being consumed".into(),
    };
    let help = match (loss, name) {
        (Loss::Overwrite, Some(name)) => format!("consume `{name}` before assigning a new value"),
        (Loss::Overwrite, None) => "consume the old value before assigning a new one".into(),
        (_, Some(name)) if g.locals[id as usize].name.is_some() => {
            format!("consume `{name}` on every path (pass it to a function or destructure it)")
        }
        _ => "consume it with `match`, destructuring, or a consuming call".into(),
    };
    note(err(sp, message)).help(help)
}

/// Rejects reading `p` (or with `store`, assigning to the projected place `p`) when a recorded
/// owner move or missing initialization in `dead` makes it unavailable.
pub(crate) fn access(
    g: &Graph,
    dead: &DeadPlaces,
    p: &Place,
    sp: TextRange,
    store: bool,
) -> Result<(), Diagnostic> {
    let Some((m, dead)) = dead
        .iter()
        .find(|(m, _)| (m.contains(p) && (!store || *m != p)) || (!store && p.contains(m)))
    else {
        return Ok(());
    };
    let whole = g.describe(m);
    let Some(site) = dead.site else {
        if store {
            let message = format!(
                "cannot assign to {} before {whole} is assigned",
                g.describe(p)
            );
            return Err(err(sp, message).help(format!("assign all of {whole} first")));
        }
        return Err(err(sp, format!("use of {whole} before it is assigned")));
    };
    let mut d = if store {
        let message = format!(
            "cannot assign to {} because {whole} was moved",
            g.describe(p)
        );
        err(sp, message).help(format!("assign all of {whole} first"))
    } else {
        let possibly = if dead.partial && !dead.looped {
            "possibly "
        } else {
            ""
        };
        let (partially, used) = if m.contains(p) {
            ("", m)
        } else {
            ("partially ", p)
        };
        let name = g
            .name(used)
            .map_or_else(String::new, |name| format!(" `{name}`"));
        let mut d = err(sp, format!("use of {possibly}{partially}moved value{name}"));
        // A partial move may come from a pattern that has no matching borrow syntax. Borrowing at
        // the move site does not fit a by-value parameter, so the help does not suggest it.
        if let Some(moved) = g.name(m).filter(|_| m.contains(p)) {
            d = d.help(if dead.looped {
                format!("assign `{moved}` again before the next iteration")
            } else {
                "move this use before the move".into()
            });
        }
        d
    };
    if dead.looped {
        d.notes.push((
            site,
            "value moved here in a previous iteration of the loop".into(),
        ));
        return Err(d);
    }
    Err(d.note(site, "value moved here"))
}

pub(crate) const LINEAR_FIELD_HELP: &str = "destructure the whole value to bind its fields";
