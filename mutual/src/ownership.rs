//! Definite initialization, moves, and linear consumption at reachable CFG entries.
//!
//! `State` tracks two independent monotone maps across control-flow joins:
//! - `dead`: unavailable places (`None` when uninitialized, `Some(span)` when moved).
//!   Joins union unavailable paths, preferring `None` so possible uninitialized reads win.
//! - `live`: linear root locals still holding an unconsumed value and their origin span.
//!   Joins also union obligations: if only one branch consumes a linear local, the join keeps it
//!   in both `dead` (forbidding later reads) and `live` (forbidding scope exit without consumption).
use crate::cfg::{Action, Exit, Graph, Id, Input, Operand, Place, Rhs};
use crate::{Diagnostic, DiagnosticKind};
use infer::Grade::Linear;
use std::collections::{BTreeMap, VecDeque};
use syntax::TextRange;

/// Ownership facts at one program point. See the module documentation for the join rules.
#[derive(Clone, Default)]
pub(crate) struct State {
    /// Places that cannot be read: `None` when uninitialized, `Some(span)` where it was moved.
    dead: BTreeMap<Place, Option<TextRange>>,
    /// Linear locals that still hold an unconsumed value, with the span that created it.
    live: BTreeMap<Id, TextRange>,
}

impl State {
    /// Forgets every fact about locals that `keep` rejects.
    pub(crate) fn retain(&mut self, keep: impl Fn(Id) -> bool) {
        self.dead.retain(|p, _| keep(p.0));
        self.live.retain(|id, _| keep(*id));
    }
}

fn err(sp: TextRange, msg: &str) -> Diagnostic {
    Diagnostic::new(DiagnosticKind::Ownership, sp, msg)
}

fn dropped(sp: TextRange, orig: TextRange) -> Diagnostic {
    let mut d = err(sp, "linear value is dropped without being consumed");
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

fn step(g: &Graph, s: &mut State, act: &Action, span: TextRange) -> Result<(), Diagnostic> {
    match act {
        Action::GuardViolation => {
            let m = "cannot move or modify the match subject in a guard";
            return Err(err(span, m));
        }
        Action::Drop(id) | Action::CheckDrop(id) => {
            if let Some(&orig) = s.live.get(id) {
                return Err(dropped(span, orig));
            }
            if matches!(act, Action::Drop(_)) {
                s.retain(|other| other != *id);
            }
        }
        #[cfg(debug_assertions)]
        Action::Live(_) | Action::Scope(_) => {}
        Action::Assign(p, Rhs::Uninit) => _ = s.dead.insert(p.clone(), None),
        Action::Assign(p, rhs) => {
            match rhs {
                Rhs::Use(v) | Rhs::Unary(_, v) | Rhs::Matches(v, _) => op(g, s, v)?,
                Rhs::Binary(_, x, y) => [x, y].into_iter().try_for_each(|v| op(g, s, v))?,
                Rhs::Make(_, xs) => xs.iter().try_for_each(|v| op(g, s, v))?,
                Rhs::Call(f, xs) => std::iter::once(f).chain(xs).try_for_each(|v| op(g, s, v))?,
                Rhs::Closure(body, ids) => {
                    ids.iter()
                        .try_for_each(|&id| access(s, &Place(id, vec![]), span, false))?;
                    check(body, State::default())?;
                }
                Rhs::Uninit => unreachable!(),
            }
            if !p.1.is_empty() {
                access(s, p, span, true)?;
            } else if g.locals[p.0 as usize].grade == Linear {
                if let Some(orig) = s.live.insert(p.0, span) {
                    return Err(dropped(span, orig));
                }
            }
            s.dead.retain(|m, _| !p.contains(m));
        }
    }
    Ok(())
}

pub(crate) fn check(g: &Graph, mut initial: State) -> Result<State, Diagnostic> {
    for (id, l) in g.locals[..g.result as usize].iter().enumerate() {
        if !l.saved && l.grade == Linear {
            initial.live.insert(id as Id, g.entry_span);
        }
    }
    let end = g.blocks.len();
    let (mut entries, mut q) = (BTreeMap::from([(0, initial)]), VecDeque::from([0]));
    while let Some(i) = q.pop_front() {
        let (mut s, b) = (entries[&i].clone(), &g.blocks[i]);
        for (a, sp) in &b.steps {
            step(g, &mut s, a, *sp)?;
        }
        let exit = &b.exit.as_ref().unwrap().0;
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
            Exit::Goto(y) => go(*y, &s),
            Exit::If(_, y, n) => [y, n].into_iter().for_each(|&to| go(to, &s)),
            Exit::Return(_) => {
                s.retain(|id| g.locals[id as usize].saved);
                go(end, &s);
            }
            Exit::Fail(_) => {}
        }
    }
    Ok(entries.remove(&end).unwrap_or_default())
}
