//! One forward traversal of a graph checks ownership and loans together.
//!
//! [`State`] pairs the owner facts of [`crate::ownership`] (moved or unassigned owner places,
//! linear obligations) with the view facts of [`crate::borrow`] (loans by view slot, holes
//! behind exclusive views, invalidated saved views). The two keep their own coordinates: owner
//! places are absolute, holes are relative to the view they were moved through, because a view
//! with several possible origins cannot record a move and its refill at one storage place
//! without losing soundness or the verdict of the inlined code. Where the two meet, at the entry
//! of a footprint call, the view-relative place is resolved through the loans to storage and
//! compared with the owner state of the traversal itself.
//!
//! Every step updates both states at the same program point, so the first failing step in
//! traversal order is reported. Within one step the items that touch a place are checked in
//! order, at each item initialization before conflicts: every operand's own read or move; every
//! capture of a closure, then its body; for a call with a known summary, argument by argument,
//! the storage the callee enters, then its footprint accesses; the owner place a view is formed
//! at, then the formation; call results; the owner store, then the view store. A view the body
//! binds and never uses is reported after the traversal.
//!
//! Joins union both states; a state arriving over a back edge is first marked as carried around
//! the loop. A `Next` exit hands each successor its own state. A `Return` keeps the facts about
//! saved locals, which a REPL session carries into its next submission, without the loop markers
//! of the body: whether a move or a loan came around a loop means something only while that body
//! is checked.
use crate::borrow::{self, Assignment, Layout, Origins, Slots};
use crate::cfg::{last_char, Action, Exit, Graph, Id, Place, Rhs};
use crate::ownership::{self, DropKind};
use crate::summary::{Summaries, Summary};
use crate::Diagnostic;
use infer::Checked;
use std::collections::{BTreeMap, VecDeque};
use syntax::TextRange;

/// Ownership facts at one program point: the owner side and the view side.
#[derive(Clone, Default)]
pub(crate) struct State {
    pub owner: ownership::State,
    pub views: borrow::State,
}

impl State {
    fn join(&mut self, other: &Self) -> bool {
        let owner = self.owner.join(&other.owner);
        let views = self.views.join(&other.views);
        owner || views
    }

    fn around(&mut self) {
        self.owner.around();
        self.views.around();
    }

    /// Forgets every fact about locals that `keep` rejects.
    pub fn retain(&mut self, keep: impl Fn(Id) -> bool) {
        self.owner.retain(&keep);
        self.views.retain(&keep);
    }

    /// Leaves the body at a `Return`: checks the views at the exit, then keeps only the facts
    /// about saved locals, with the loop markers of both sides forgotten. The same rule applies
    /// to owner moves and to loans.
    fn returning(
        &mut self,
        layout: &Layout,
        results: &mut Origins,
        sp: TextRange,
    ) -> Result<(), Diagnostic> {
        self.views.returning(layout, results, sp)?;
        self.owner.forget_loops();
        self.views.forget_loops();
        let g = layout.graph;
        self.retain(|id| {
            debug_assert!((id as usize) < g.locals.len(), "slot outside graph");
            g.locals[id as usize].saved
        });
        Ok(())
    }
}

pub(crate) struct Outcome {
    pub state: State,
    pub summary: Summary,
}

/// Checks `g` from `initial` and returns the state at its exit with its inferred summary.
pub(crate) fn check(
    types: &Checked,
    summaries: &Summaries,
    g: &Graph,
    mut initial: State,
) -> Result<Outcome, Diagnostic> {
    let layout = Layout::new(types, g, summaries);
    let points = layout.liveness();
    initial.owner.obligations(g);
    initial.views.parameters(&layout);
    let pass = Pass { layout, points };
    let (state, results) = pass.traverse(initial)?;
    if let Some(unused) = pass.layout.unused_view(&pass.points) {
        return Err(unused);
    }
    Ok(Outcome {
        state,
        summary: pass.layout.summary(&results),
    })
}

/// One traversal: the view layout of the graph and the live slots at every point.
struct Pass<'a> {
    layout: Layout<'a>,
    points: Vec<Vec<Slots>>,
}

impl<'a> Pass<'a> {
    /// Runs the worklist to a fixpoint and returns the state after `Return` with the loans the
    /// result slots hold there.
    fn traverse(&self, initial: State) -> Result<(State, Origins), Diagnostic> {
        let g = self.layout.graph;
        let end = g.blocks.len();
        let back = g.back_edges();
        let mut entries = BTreeMap::from([(0, initial)]);
        let mut queue = VecDeque::from([0]);
        let mut visited = vec![false; end];
        let mut results = Origins::new();
        while let Some(i) = queue.pop_front() {
            let first_visit = !std::mem::replace(&mut visited[i], true);
            let mut s = entries[&i].clone();
            let b = &g.blocks[i];
            for (j, (action, sp)) in b.steps.iter().enumerate() {
                let live = (&self.points[i][j], &self.points[i][j + 1]);
                self.step(&mut s, (i, j), (action, *sp), live, first_visit)?;
                s.views.check_holes(&self.layout, Some(live.1), "", *sp)?;
            }
            let (exit, sp) = b.exit.as_ref().unwrap();
            self.layout.position((i, b.steps.len()));
            if let Exit::If(v, ..) | Exit::Return(v) = exit {
                s.owner.operand(g, v)?;
                let live = self.points[i].last().unwrap();
                s.views.exit_operand(&self.layout, v, live, *sp)?;
            }
            let mut go = |to: usize, s: &State| -> Result<(), Diagnostic> {
                if to < end {
                    // The path that skips a refill leaves at the end of the branch or loop.
                    let live = Some(&self.points[to][0]);
                    s.views
                        .check_holes(&self.layout, live, " on every path", last_char(*sp))?;
                }
                let carried;
                let s = if back.contains(&(i, to)) {
                    let mut state = s.clone();
                    state.around();
                    carried = state;
                    &carried
                } else {
                    s
                };
                let changed = match entries.get_mut(&to) {
                    Some(prev) => prev.join(s),
                    None => {
                        entries.insert(to, s.clone());
                        true
                    }
                };
                if changed && to < end {
                    queue.push_back(to);
                }
                Ok(())
            };
            match exit {
                Exit::Next {
                    len,
                    state,
                    item,
                    body,
                    exhausted,
                } => {
                    s.owner.read(g, &Place(*state, vec![]), *sp)?;
                    let mut full = s.clone();
                    full.owner.next_item(g, *state, *item, *len, *sp)?;
                    go(*body, &full)?;
                    s.owner.exhausted(*state);
                    go(*exhausted, &s)?;
                }
                Exit::Goto(to) => go(*to, &s)?,
                Exit::If(_, yes, no) => {
                    go(*yes, &s)?;
                    go(*no, &s)?;
                }
                Exit::Return(_) => {
                    s.returning(&self.layout, &mut results, *sp)?;
                    go(end, &s)?;
                }
                Exit::Fail(_) => {}
            }
        }
        Ok((entries.remove(&end).unwrap_or_default(), results))
    }

    /// Checks the action at step `at`, running each owner transition before the loan transition
    /// at the same point. The accesses of the action itself are checked against the slots live
    /// before it; what it forms and stores is checked against the slots live after it, and a
    /// conflicting holder's next use is then searched after the step too.
    fn step(
        &self,
        s: &mut State,
        at: (usize, usize),
        (action, sp): (&'a Action, TextRange),
        (live, after): (&Slots, &Slots),
        first_visit: bool,
    ) -> Result<(), Diagnostic> {
        let layout = &self.layout;
        let g = layout.graph;
        layout.position(at);
        match action {
            Action::DiscardLinear(root) => return Err(s.owner.discard(g, *root, sp)),
            Action::Unpack { root, fields } => {
                let whole = s.owner.unpack(g, *root, sp)?;
                s.views.unpack(layout, *root, fields, live, sp)?;
                s.owner.bind(g, fields, whole, sp)?;
            }
            Action::Drop(id) | Action::DropRest(id) | Action::CheckDrop(id) => {
                let kind = match action {
                    Action::DropRest(_) => DropKind::LoopExit,
                    Action::CheckDrop(_) => DropKind::Check,
                    _ => DropKind::Scope,
                };
                s.owner.drop(g, *id, kind, sp)?;
                if kind.forgets() {
                    s.views.drop(layout, *id, live, sp)?;
                }
            }
            #[cfg(debug_assertions)]
            Action::Live(_) | Action::Scope(_) => {}
            Action::Assign { dst, rhs, grade } => {
                let carried = s.owner.carried(rhs);
                let mut a = Assignment::new(layout, dst, rhs, sp);
                // The items that touch a place, in order. Each checks initialization, on the
                // owner side then behind the views, before conflicts.
                for (i, v) in rhs.operands().enumerate() {
                    s.owner.operand(g, v)?;
                    s.views.operand(layout, &mut a, i, v, live)?;
                }
                if let Rhs::Closure(body, ids) = rhs {
                    for id in ids {
                        let p = Place(*id, vec![]);
                        s.owner.read(g, &p, sp)?;
                        s.views.capture(layout, &p, live, sp)?;
                    }
                    if first_visit {
                        check(layout.types, layout.summaries, body, State::default())?;
                    }
                }
                // A call with a known summary runs once every argument is evaluated, so a later
                // argument may move storage an earlier one points to.
                for (parameter, v) in a.arguments() {
                    s.views.entry(layout, parameter, v, s.owner.dead())?;
                    s.views.footprint(layout, parameter, v, live)?;
                }
                s.owner.source(g, layout.summaries, dst, rhs, sp)?;
                s.views.form(layout, &mut a, live)?;
                layout.position((at.0, at.1 + 1));
                s.views.results(layout, &mut a, after)?;
                s.owner.store(g, dst, rhs, *grade, carried, sp)?;
                s.views.store(layout, a, after, *grade)?;
            }
        }
        Ok(())
    }
}
