//! Definite initialization, moves, and linear consumption at reachable CFG entries.
//!
//! `State` tracks two independent monotone maps across control-flow joins:
//! - `dead`: unavailable places, uninitialized or moved.
//!   Joins union unavailable paths, preferring uninitialized so possible uninitialized reads win.
//! - `live`: linear root locals still holding an unconsumed value and their origin span.
//!   Joins also union obligations: if only one branch consumes a linear local, the join keeps it
//!   in both `dead` (forbidding later reads) and `live` (forbidding scope exit without consumption).
//!
//! Whether a move happened on every incoming path or in an earlier loop iteration only shapes
//! the message.
use crate::cfg::{Action, Exit, Graph, Id, Input, Operand, Place, Projection, Rhs};
use crate::summary::{Summaries, Summary};
use crate::{Diagnostic, DiagnosticKind};
use infer::Grade::Linear;
use std::collections::{BTreeMap, VecDeque};
use syntax::TextRange;

/// Why a place cannot be read.
#[derive(Clone, Copy, PartialEq, Eq)]
struct Dead {
    /// Where the value was moved, or `None` when it was never assigned.
    site: Option<TextRange>,
    /// Some incoming path still holds the value.
    partial: bool,
    /// Every path that moved the value went around a loop since the move.
    looped: bool,
}

impl Dead {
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

/// A linear value that must be consumed: where it was created and the local that names it.
#[derive(Clone, Copy)]
struct Obligation {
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

/// Ownership facts at one program point. See the module documentation for the join rules.
#[derive(Clone, Default)]
pub(crate) struct State {
    dead: BTreeMap<Place, Dead>,
    origins: crate::borrow::Origins,
    /// Saved views invalidated by their owner, read by the session to clear them.
    pub(crate) invalid: crate::borrow::Slots,
    /// The owner access that invalidated each view in `invalid`.
    owner_uses: crate::borrow::Invalid,
    live: BTreeMap<Id, Obligation>,
}

impl State {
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

    /// Forgets every fact about locals that `keep` rejects.
    pub(crate) fn retain(&mut self, keep: impl Fn(Id) -> bool) {
        self.invalid.retain(|p| keep(p.0));
        self.owner_uses.retain(|p, _| keep(p.0));
        self.origins.retain(|p, _| keep(p.0));
        self.dead.retain(|p, _| keep(p.0));
        self.live.retain(|id, _| keep(*id));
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

fn access(g: &Graph, s: &State, p: &Place, sp: TextRange, store: bool) -> Result<(), Diagnostic> {
    let Some((m, dead)) = s
        .dead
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

fn op(g: &Graph, s: &mut State, Operand(i, sp): &Operand) -> Result<(), Diagnostic> {
    if let Input::Read(p) | Input::Move(p) = i {
        access(g, s, p, *sp, false)?;
        if matches!(i, Input::Move(_)) {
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
                return Ok(()); // The loan checker tracks holes relative to the exclusive view.
            }
            if !p.1.is_empty() && g.locals[p.0 as usize].grade == Linear {
                let root = g.describe(&Place(p.0, vec![]));
                let message = format!("cannot move {} out of linear value {root}", g.describe(p));
                return Err(err(*sp, message).help(LINEAR_FIELD_HELP));
            }
            if p.1.is_empty() {
                s.live.remove(&p.0);
            }
            let dead = Dead {
                site: Some(*sp),
                partial: false,
                looped: false,
            };
            s.dead.insert(p.clone(), dead);
        }
    }
    Ok(())
}

pub(crate) const LINEAR_FIELD_HELP: &str = "destructure the whole value to bind its fields";

fn step(
    types: &infer::Checked,
    summaries: &Summaries,
    g: &Graph,
    s: &mut State,
    act: &Action,
    first_visit: bool,
    span: TextRange,
) -> Result<(), Diagnostic> {
    match act {
        Action::DiscardLinear(root) => {
            let value = s.live.get(root).copied().unwrap_or(Obligation {
                origin: span,
                name: *root,
            });
            return Err(dropped(g, span, *root, value, Loss::Scope));
        }
        Action::Unpack { root, fields } => {
            let whole = s.live.get(root).copied();
            op(g, s, &Operand(Input::Move(Place(*root, vec![])), span))?;
            for field in fields {
                let dst = field.binding;
                s.dead.remove(&Place(dst, vec![]));
                s.activate(g, dst, whole.filter(|_| field.path.is_empty()), span)?;
            }
        }
        Action::DropRest(id) | Action::Drop(id) | Action::CheckDrop(id) => {
            if let Some(&value) = s.live.get(id) {
                let loss = if matches!(act, Action::DropRest(_)) {
                    Loss::LoopExit
                } else {
                    Loss::Scope
                };
                return Err(dropped(g, span, *id, value, loss));
            }
            if !matches!(act, Action::CheckDrop(_)) {
                s.retain(|other| other != *id);
            }
        }
        #[cfg(debug_assertions)]
        Action::Live(_) | Action::Scope(_) => {}
        Action::Assign {
            dst: p,
            rhs: Rhs::Uninit,
            ..
        } => {
            let dead = Dead {
                site: None,
                partial: false,
                looped: false,
            };
            s.dead.insert(p.clone(), dead);
        }
        Action::Assign { dst: p, rhs, grade } => {
            let carried = match rhs {
                Rhs::Use(Operand(Input::Move(Place(src, path)), _)) if path.is_empty() => {
                    s.live.get(src).copied()
                }
                _ => None,
            };
            for operand in rhs.operands() {
                op(g, s, operand)?;
            }
            match rhs {
                Rhs::Call(_, xs) => {
                    for arg in xs {
                        let (Input::Read(dst) | Input::Move(dst)) = &arg.0 else {
                            continue;
                        };
                        if !dst.1.is_empty() {
                            continue;
                        }
                        let Some(src) = g.borrow_source(dst.0) else {
                            continue;
                        };
                        if let Some(places) = summaries.borrow_init_places(g, dst, src) {
                            for place in &places {
                                access(g, s, place, arg.1, false)?;
                            }
                        }
                    }
                }
                Rhs::Closure(body, ids) => {
                    ids.iter()
                        .try_for_each(|&id| access(g, s, &Place(id, vec![]), span, false))?;
                    if first_visit {
                        check(types, summaries, body, State::default())?;
                    }
                }
                Rhs::Borrow(_, src) => match summaries.borrow_init_places(g, p, src) {
                    Some(places) => {
                        for prefix in src.deref_prefixes() {
                            access(g, s, &prefix, span, false)?;
                        }
                        for place in &places {
                            access(g, s, place, span, false)?;
                        }
                    }
                    None => access(g, s, src, span, false)?,
                },
                Rhs::Freeze(src) => access(g, s, src, span, false)?,
                _ => {}
            }
            if p.1.is_empty() {
                s.activate(g, p.0, carried, span)?;
            } else {
                access(g, s, p, span, true)?;
                if *grade == Linear && !p.1.contains(&Projection::Deref) {
                    if let Some(&value) = s.live.get(&p.0) {
                        return Err(dropped(g, span, p.0, value, Loss::Overwrite));
                    }
                }
            }
            s.dead.retain(|m, _| !p.contains(m));
        }
    }
    Ok(())
}

pub(crate) struct Outcome {
    pub state: State,
    pub summary: Summary,
}

/// Checks `g` and returns the state at its exit with its inferred summary.
pub(crate) fn check(
    types: &infer::Checked,
    summaries: &Summaries,
    g: &Graph,
    mut initial: State,
) -> Result<Outcome, Diagnostic> {
    let origins = std::mem::take(&mut initial.origins);
    let invalid = std::mem::take(&mut initial.owner_uses);
    let moves = check_moves(types, summaries, g, initial);
    let outcome = crate::borrow::check(crate::borrow::CheckInput {
        types,
        graph: g,
        origins,
        invalid,
        summaries,
        #[cfg(debug_assertions)]
        initialized_operands: moves.is_ok(),
    })?;
    let mut state = moves?;
    state.origins = outcome.origins;
    state.invalid = outcome.invalid.keys().cloned().collect();
    state.owner_uses = outcome.invalid;
    Ok(Outcome {
        state,
        summary: outcome.summary,
    })
}

fn check_moves(
    types: &infer::Checked,
    summaries: &Summaries,
    g: &Graph,
    mut initial: State,
) -> Result<State, Diagnostic> {
    for (id, l) in g.locals[..g.result as usize].iter().enumerate() {
        if !l.saved && l.grade == Linear {
            let value = Obligation {
                origin: g.entry_span,
                name: id as Id,
            };
            initial.live.insert(id as Id, value);
        }
    }
    let end = g.blocks.len();
    let (mut entries, mut q) = (BTreeMap::from([(0, initial)]), VecDeque::from([0]));
    let mut visited = vec![false; end];
    let back = g.back_edges();
    while let Some(i) = q.pop_front() {
        let first_visit = !std::mem::replace(&mut visited[i], true);
        let (mut s, b) = (entries[&i].clone(), &g.blocks[i]);
        for (a, sp) in &b.steps {
            step(types, summaries, g, &mut s, a, first_visit, *sp)?;
        }
        let (exit, span) = b.exit.as_ref().unwrap();
        if let Exit::If(v, ..) | Exit::Return(v) = exit {
            op(g, &mut s, v)?;
        }
        let mut go = |to, s: &State| {
            let fresh = !entries.contains_key(&to);
            let mut ch = fresh;
            let dst = entries.entry(to).or_default();
            for (&id, &value) in &s.live {
                ch |= !dst.live.contains_key(&id);
                dst.live.entry(id).or_insert(value);
            }
            let looped = back.contains(&(i, to));
            for (k, &v) in &s.dead {
                let v = Dead {
                    looped: v.looped || looped,
                    ..v
                };
                let joined = match dst.dead.get(k) {
                    Some(&old) => old.join(v),
                    None => Dead {
                        partial: v.partial || !fresh,
                        ..v
                    },
                };
                if dst.dead.insert(k.clone(), joined) != Some(joined) {
                    ch = true;
                }
            }
            for (k, old) in &mut dst.dead {
                if !old.partial && !s.dead.contains_key(k) {
                    old.partial = true;
                    ch = true;
                }
            }
            if ch && to < end {
                q.push_back(to);
            }
        };
        match exit {
            Exit::Next {
                state,
                item,
                body,
                exhausted,
                len,
            } => {
                access(g, &s, &Place(*state, vec![]), *span, false)?;
                let mut full = s.clone();
                let elements = s.live.get(state).copied();
                if *len <= 1 {
                    full.live.remove(state);
                }
                full.dead.remove(&Place(*item, vec![]));
                full.activate(g, *item, elements, *span)?;
                go(*body, &full);
                s.live.remove(state);
                go(*exhausted, &s);
            }
            Exit::Goto(y) => go(*y, &s),
            Exit::If(_, y, n) => [y, n].into_iter().for_each(|&to| go(to, &s)),
            Exit::Return(_) => {
                s.retain(|id| {
                    debug_assert!(
                        (id as usize) < g.locals.len(),
                        "ownership slot outside graph"
                    );
                    g.locals[id as usize].saved
                });
                go(end, &s);
            }
            Exit::Fail(_) => {}
        }
    }
    Ok(entries.remove(&end).unwrap_or_default())
}
