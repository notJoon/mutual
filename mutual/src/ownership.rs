//! Definite initialization, moves, and linear consumption at reachable CFG entries.
//!
//! `State` tracks two independent monotone maps across control-flow joins:
//! - `dead`: unavailable places (`None` when uninitialized, `Some(span)` when moved).
//!   Joins union unavailable paths, preferring `None` so possible uninitialized reads win.
//! - `live`: linear root locals still holding an unconsumed value and their origin span.
//!   Joins also union obligations: if only one branch consumes a linear local, the join keeps it
//!   in both `dead` (forbidding later reads) and `live` (forbidding scope exit without consumption).
use crate::cfg::{Action, Exit, Graph, Id, Input, Operand, Place, Projection, Rhs};
use crate::summary::{Summaries, Summary};
use crate::{Diagnostic, DiagnosticKind};
use infer::Grade::Linear;
use std::collections::{BTreeMap, VecDeque};
use syntax::TextRange;

/// Ownership facts at one program point. See the module documentation for the join rules.
#[derive(Clone, Default)]
pub(crate) struct State {
    /// Places that cannot be read: `None` when uninitialized, `Some(span)` where it was moved.
    dead: BTreeMap<Place, Option<TextRange>>,
    origins: crate::borrow::Origins,
    pub(crate) invalid: crate::borrow::Slots,
    /// Linear locals that still hold an unconsumed value, with the span that created it.
    live: BTreeMap<Id, TextRange>,
}

impl State {
    fn activate(&mut self, g: &Graph, id: Id, span: TextRange) -> Result<(), Diagnostic> {
        if g.locals[id as usize].grade == Linear {
            if let Some(orig) = self.live.insert(id, span) {
                return Err(dropped(span, orig, false));
            }
        }
        Ok(())
    }

    /// Forgets every fact about locals that `keep` rejects.
    pub(crate) fn retain(&mut self, keep: impl Fn(Id) -> bool) {
        self.invalid.retain(|p| keep(p.0));
        self.origins.retain(|p, _| keep(p.0));
        self.dead.retain(|p, _| keep(p.0));
        self.live.retain(|id, _| keep(*id));
    }
}

fn err(sp: TextRange, msg: &str) -> Diagnostic {
    Diagnostic::new(DiagnosticKind::Ownership, sp, msg)
}

fn dropped(sp: TextRange, orig: TextRange, loop_exit: bool) -> Diagnostic {
    let (message, help) = if loop_exit {
        (
            "leaving the loop drops linear elements that were not consumed",
            Some("consume every element before leaving the loop, or iterate over a view `&a`"),
        )
    } else {
        ("linear value is dropped without being consumed", None)
    };
    let mut d = err(sp, message);
    d.help = help;
    d.related = Some((orig, "linear value originated here"));
    d
}

fn access(s: &State, p: &Place, sp: TextRange, store: bool) -> Result<(), Diagnostic> {
    if let Some((_, site)) = s
        .dead
        .iter()
        .find(|(m, _)| (m.contains(p) && (!store || *m != p)) || (!store && p.contains(m)))
    {
        let msg = site.map_or("read of an uninitialized local", |_| {
            "use of a possibly moved value"
        });
        let mut d = err(sp, msg);
        d.related = site.map(|at| (at, "value moved here"));
        return Err(d);
    }
    Ok(())
}

fn op(g: &Graph, s: &mut State, Operand(i, sp): &Operand) -> Result<(), Diagnostic> {
    if let Input::Read(p) | Input::Move(p) = i {
        access(s, p, *sp, false)?;
        if matches!(i, Input::Move(_)) {
            if p.1
                .iter()
                .any(|proj| matches!(proj, Projection::Index { .. }))
            {
                return Err(err(
                    *sp,
                    "cannot move a non-Copy value out of an indexed place",
                ));
            }
            if p.1.contains(&Projection::Deref) {
                return Ok(()); // The loan checker tracks holes relative to the exclusive view.
            }
            if !p.1.is_empty() && g.locals[p.0 as usize].grade == Linear {
                let mut d = err(*sp, "cannot move a field out of a linear value");
                d.help = Some("destructure the whole value to bind its fields");
                return Err(d);
            }
            if p.1.is_empty() {
                s.live.remove(&p.0);
            }
            s.dead.insert(p.clone(), Some(*sp));
        }
    }
    Ok(())
}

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
            return Err(dropped(
                span,
                s.live.get(root).copied().unwrap_or(span),
                false,
            ))
        }
        Action::Unpack { root, fields } => {
            op(g, s, &Operand(Input::Move(Place(*root, vec![])), span))?;
            for field in fields {
                let dst = field.binding;
                s.dead.remove(&Place(dst, vec![]));
                s.activate(g, dst, span)?;
            }
        }
        Action::DropRest(id) | Action::Drop(id) | Action::CheckDrop(id) => {
            if let Some(&orig) = s.live.get(id) {
                return Err(dropped(span, orig, matches!(act, Action::DropRest(_))));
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
        } => _ = s.dead.insert(p.clone(), None),
        Action::Assign { dst: p, rhs, grade } => {
            for operand in rhs.operands() {
                op(g, s, operand)?;
            }
            match rhs {
                Rhs::Closure(body, ids) => {
                    ids.iter()
                        .try_for_each(|&id| access(s, &Place(id, vec![]), span, false))?;
                    if first_visit {
                        check(types, summaries, body, State::default())?;
                    }
                }
                Rhs::Borrow(_, p) | Rhs::Freeze(p) => access(s, p, span, false)?,
                _ => {}
            }
            if p.1.is_empty() {
                s.activate(g, p.0, span)?;
            } else {
                access(s, p, span, true)?;
                if *grade == Linear && !p.1.contains(&Projection::Deref) {
                    if let Some(&orig) = s.live.get(&p.0) {
                        return Err(dropped(span, orig, false));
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

/// Checks `g` and returns the state at its exit with the `ret` summary of its result.
pub(crate) fn check(
    types: &infer::Checked,
    summaries: &Summaries,
    g: &Graph,
    mut initial: State,
) -> Result<Outcome, Diagnostic> {
    let origins = std::mem::take(&mut initial.origins);
    let invalid = std::mem::take(&mut initial.invalid);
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
    state.invalid = outcome.invalid;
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
            initial.live.insert(id as Id, g.entry_span);
        }
    }
    let end = g.blocks.len();
    let (mut entries, mut q) = (BTreeMap::from([(0, initial)]), VecDeque::from([0]));
    let mut visited = vec![false; end];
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
            let mut ch = !entries.contains_key(&to);
            let dst = entries.entry(to).or_default();
            for (&id, &orig) in &s.live {
                ch |= !dst.live.contains_key(&id);
                dst.live.entry(id).or_insert(orig);
            }
            for (k, &v) in &s.dead {
                if dst.dead.get(k).is_none_or(|o| v.is_none() && o.is_some()) {
                    dst.dead.insert(k.clone(), v);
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
                access(&s, &Place(*state, vec![]), *span, false)?;
                let mut full = s.clone();
                if *len <= 1 {
                    full.live.remove(state);
                }
                full.dead.remove(&Place(*item, vec![]));
                full.activate(g, *item, *span)?;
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
