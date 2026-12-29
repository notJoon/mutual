//! Checks definite initialization and possible moves at reachable CFG entries.
//! Each unavailable place maps to its move site or to `None` for an uninitialized local.
//! Joins union unavailable paths, so only places initialized on every incoming path remain usable.
//! Loop back edges revisit a block until its entry state stops changing.
//! A read, move or capture rejects an unavailable ancestor, descendant or the place itself.
//! A store restores its destination and descendants but requires every strict ancestor to be available.
//! A guard violation rejects a move overlapping the subject or a store to the same root.
use crate::cfg::{Action, Exit, Graph, Input, Operand, Place, Rhs};
use crate::{Diagnostic, DiagnosticKind};
use std::collections::{BTreeMap, VecDeque};
use syntax::TextRange;

pub(crate) type State = BTreeMap<Place, Option<TextRange>>;

fn access(s: &State, p: &Place, sp: TextRange, store: bool) -> Result<(), Diagnostic> {
    if let Some((_, site)) = s
        .iter()
        .find(|(m, _)| (m.contains(p) && (!store || *m != p)) || (!store && p.contains(m)))
    {
        let msg = site.map_or("read of an uninitialized local", |_| {
            "use of a possibly moved value"
        });
        let mut d = Diagnostic::new(DiagnosticKind::Ownership, sp, msg);
        d.related = site.map(|at| (at, "value moved here"));
        return Err(d);
    }
    Ok(())
}

fn op(s: &mut State, Operand(i, sp): &Operand) -> Result<(), Diagnostic> {
    if let Input::Read(p) | Input::Move(p) = i {
        access(s, p, *sp, false)?;
        if matches!(i, Input::Move(_)) {
            s.insert(p.clone(), Some(*sp));
        }
    }
    Ok(())
}

fn step(s: &mut State, act: &Action, span: TextRange) -> Result<(), Diagnostic> {
    match act {
        Action::GuardViolation => {
            let m = "cannot move or modify the match subject in a guard";
            return Err(Diagnostic::new(DiagnosticKind::Ownership, span, m));
        }
        Action::Drop(id) => s.retain(|p, _| p.0 != *id),
        #[cfg(debug_assertions)]
        Action::Live(_) | Action::Scope(_) => {}
        Action::Assign(p, rhs) => {
            match rhs {
                Rhs::Use(v) | Rhs::Unary(_, v) | Rhs::Matches(v, _) => op(s, v)?,
                Rhs::Binary(_, x, y) => [x, y].into_iter().try_for_each(|v| op(s, v))?,
                Rhs::Make(_, xs) => xs.iter().try_for_each(|v| op(s, v))?,
                Rhs::Call(f, xs) => std::iter::once(f).chain(xs).try_for_each(|v| op(s, v))?,
                Rhs::Closure(_, ids) => ids
                    .iter()
                    .try_for_each(|&id| access(s, &Place(id, vec![]), span, false))?,
                Rhs::Uninit => {}
            }
            if !p.1.is_empty() {
                access(s, p, span, true)?;
            }
            s.retain(|m, _| !p.contains(m));
            if matches!(rhs, Rhs::Uninit) {
                s.insert(p.clone(), None);
            }
        }
    }
    Ok(())
}

pub(crate) fn check(graph: &Graph, initial: State) -> Result<State, Diagnostic> {
    for (act, _) in graph.blocks.iter().flat_map(|b| &b.steps) {
        if let Action::Assign(_, Rhs::Closure(body, _)) = act {
            check(body, State::default())?;
        }
    }
    let end = graph.blocks.len();
    let (mut entries, mut q) = (BTreeMap::from([(0, initial)]), VecDeque::from([0]));
    while let Some(i) = q.pop_front() {
        let (mut s, b) = (entries[&i].clone(), &graph.blocks[i]);
        for (a, sp) in &b.steps {
            step(&mut s, a, *sp)?;
        }
        let exit = &b.exit.as_ref().unwrap().0;
        if let Exit::If(v, ..) | Exit::Return(v) = exit {
            op(&mut s, v)?;
        }
        let mut go = |to, s: &State| {
            let mut ch = !entries.contains_key(&to);
            let dst = entries.entry(to).or_default();
            for (k, &v) in s {
                if dst.get(k).is_none_or(|o| v.is_none() && o.is_some()) {
                    dst.insert(k.clone(), v);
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
                s.retain(|p, _| graph.locals[p.0 as usize].saved);
                go(end, &s);
            }
            Exit::Fail(_) => {}
        }
    }
    Ok(entries.remove(&end).unwrap_or_default())
}
