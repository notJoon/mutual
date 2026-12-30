import Mutual.Model

/-! Exhaustive search over small programs. Prints the first counterexample of each property. -/

open Mutual

def places : List Path := [[0], [0, 0], [0, 1], [1]]
def rels : List Path := [[], [0], [1]]
def modes : List Mode := [.R, .W]

/-- All lists of length at most `n` over `xs`. -/
def upTo (xs : List α) : Nat → List (List α)
  | 0 => [[]]
  | n + 1 => [] :: (xs.flatMap fun x => (upTo xs n).map (x :: ·))

def product (xs : List (List α)) : List (List α) :=
  xs.foldr (fun choices rest => choices.flatMap fun x => rest.map (x :: ·)) [[]]

def subsets (xs : List α) : List (List α) :=
  xs.foldr (fun x rest => rest ++ rest.map (x :: ·)) [[]]

def fail (message : String) : IO α := throw (IO.userError message)

/-- Choose each view ID at most once and return the IDs in scope at the call. -/
def prefixes : List Nat → List (List Stmt × List Nat)
  | [] => [([], [])]
  | v :: vs =>
    let rest := prefixes vs
    rest ++ rest.flatMap fun (pre, seen) =>
      places.flatMap fun p => modes.flatMap fun m =>
        (List.range (pre.length + 1)).map fun i =>
          (pre.insertIdx i (.borrow v p m), v :: seen)

def accs (n : Nat) : List BodyAcc :=
  (List.range n).flatMap fun s => rels.flatMap fun r => [BodyOp.R, .W, .move].map fun m => ⟨s, r, m⟩

def calls (seen : List Nat) : List (List BodyAcc × List Arg) :=
  [1, 2].flatMap fun n =>
    (upTo (places.map Arg.place ++ seen.map Arg.view) n).filter (·.length == n)
      |>.flatMap fun args =>
      (upTo (accs n) 2).map fun body => (body, args)

def ops := (List.range 2).flatMap fun s => rels.flatMap fun p =>
  [BodyOp.R, .move, .W, .linearStore].map fun op => (⟨s,p,op⟩ : BodyAcc)

def searchRefills : IO Unit := do
  let mut executions := 0
  let mut accepted := 0
  let mut death := 0
  let origins := fun (s : Nat) => if s == 0 then [[0],[1]] else [[0]]
  for body in upTo ops 3 do
    for normal in [true, false] do
      let ok := checkRefills origins normal true {} body
      for choice in origins 0 do
        executions := executions + 1
        let bad := readsUninit (fun s => if s == 0 then choice else [0]) [] body
        if ok then accepted := accepted + 1
        if ok && bad then fail s!"refill: {repr (body,normal,choice)}"
        if bad && checkRefills origins normal false {} body then death := death + 1
  IO.println s!"refill executions {executions}, accepted {accepted}, unsafe without death check {death}"
  if death == 0 then fail "missing death-check witness"

def searchAliases : IO Unit := do
  let aliases := upTo (ops.filter (·.path.isEmpty)) 3
  for body in aliases do
    let pg : Prog := {pre := [], args := [.place [0],.place [0]], post := [], body}
    if inlineOk pg && executionReadsUninit pg [] then fail s!"aliased inline: {repr pg}"
  IO.println s!"aliased inline bodies {aliases.length}"

structure Witness where
  count : Nat := 0
  first : Option Prog := none
  deriving Inhabited

def Witness.record (w : Witness) (hit : Bool) (pg : Prog) : Witness :=
  if hit then ⟨w.count + 1, w.first <|> some pg⟩ else w

structure Counts where
  programs : Nat := 0
  withMoves : Nat := 0
  formed : Nat := 0
  returned : Nat := 0
  acceptedReturns : Nat := 0
  comparedReturns : Nat := 0
  returnChoices : Nat := 0
  executions : Nat := 0
  splits : Nat := 0
  withoutLive : Witness := {}
  withoutDisjoint : Witness := {}
  inlineOnly : Witness := {}
  moveRoot : Witness := {}
  moveRead : Witness := {}
  deriving Inhabited

/-- Run every staged property on the same argument evaluation and entry state. -/
def checkStaged (pg : Prog) (steps : List ArgStep) (counts : Counts) : IO Counts := do
  let run := evaluated pg steps
  let stmts := argStorage steps
  let after := checkStorage pg [] pg.moved stmts
  let wf := mutArgsWf pg steps
  let ok := stagedVerdict run wf after
  let returned := !pg.returns.isEmpty
  let hasMove := pg.body.any (·.mode == .move)
  let formed := wellFormed pg
  unless formed == bodyOk pg do fail s!"ill-scoped search input: {repr pg}"
  let choices := product (resultPlaces run)
  let allSafe := choices.all fun pick => runtimeOk run pick
  let readWitness := hasMove && !allSafe && callWithEffect run moveAsRead
  let concrete := subsets pg.moved
  let mut c := {counts with
    programs := counts.programs + 1
    formed := counts.formed + formed.toNat
    withMoves := counts.withMoves + hasMove.toNat
    returned := counts.returned + returned.toNat
    acceptedReturns := counts.acceptedReturns + (returned && ok).toNat
    returnChoices := counts.returnChoices + (if returned then choices.length else 0)
    executions := counts.executions + concrete.length
    moveRead := counts.moveRead.record (!formed && readWitness) run}
  if ok && !allSafe then fail s!"callOk_runtimeOk: {repr (pg,steps)}"
  if bodyOk run && readWitness then fail s!"need_moveW (refilled): {repr run}"
  if ok then
    let argOps := stmts.flatMap (Stmt.storage pg [])
    for dead in concrete do
      if readsUninitAt run argOps dead then fail s!"callOk_no_uninit: {repr (pg,steps,dead)}"
  if let some moved := after then
    let atCall := {run with moved}
    let direct := inlineOk atCall
    let live := viewArgsLiveOut atCall
    let disjoint := slotsDisjoint atCall
    let stores := noStoreMoved atCall
    let compare := wf && live && disjoint && stores
    let required := [
      ("callOk_inlineOk", ok && !direct),
      ("verdict_eq_noReserve", compare && ok != direct),
      ("inlineOk_no_uninit", direct && readsUninitAt atCall [] moved)]
    for (name,bad) in required do
      if bad then fail s!"{name}: {repr (pg,steps)}"
    c := {c with
      comparedReturns := c.comparedReturns + (returned && compare).toNat
      splits := c.splits + (wf && live && disjoint && !stores && direct && !ok).toNat
      withoutLive := c.withoutLive.record (formed && wf && disjoint && stores && direct != ok) atCall
      withoutDisjoint := c.withoutDisjoint.record (formed && wf && live && stores && direct != ok) atCall
      inlineOnly := c.inlineOnly.record (formed && wf && direct && !ok) atCall
      moveRoot := c.moveRoot.record (formed && hasMove && wf && live && disjoint && direct &&
        !callWithEffect atCall moveAtRoot) atCall}
  return c

def report (label : String) (c : Counts) : IO Unit := do
  IO.println s!"{label}: {c.programs}, with moves {c.withMoves}, well-formed {c.formed}, executions {c.executions}"
  IO.println s!"returned {c.returned}, accepted {c.acceptedReturns}, comparisons {c.comparedReturns}, choices {c.returnChoices}"
  IO.println s!"partial-move splits {c.splits}"
  for (name,w) in [("without viewArgsLiveOut", c.withoutLive), ("without slotsDisjoint", c.withoutDisjoint),
      ("inline accepts, call rejects", c.inlineOnly), ("need_movePath (refilled)", c.moveRoot),
      ("need_moveW (bodyOk false)", c.moveRead)] do
    IO.println s!"{name}: {w.count}"
    if let some pg := w.first then IO.println s!"  e.g. {repr pg}"

def returnOptions : List (List ReturnView) := [[], [.field (.field (.slot 0) 0) 1],
  [.choice (.field (.slot 0) 0) (.slot 1), .slot 1]]

def postUses (seen : List Nat) (returns : List ReturnView) :=
  seen.map (fun v => Stmt.use (.caller v)) ++ (List.range returns.length).map fun i =>
    Stmt.readResult i (if i == 0 then [] else [1])

def searchStaged : IO Unit := do
  let contexts : List (List Stmt × List Arg) := [
    ([], [.place [0], .place [0,0]]), ([], [.place [0], .place [1]]),
    ([.borrow 0 [0] .W], [.view 0, .place [1]]),
    ([.borrow 0 [0] .R], [.view 0, .place [0]])]
  let fullSteps := upTo [ArgStep.mutArg 0, .mutArg 1, .owner [0,0] .R, .owner [0,0] .W,
    .move [0,0], .move [0,1]] 2
  let refilled := rels.map fun p => [⟨0,p,BodyOp.move⟩, ⟨0,p,.W⟩]
  let aliasBodies : List (List BodyAcc) := [[⟨0,[],.R⟩, ⟨1,[],.W⟩], [⟨1,[],.R⟩, ⟨1,[],.W⟩]]
  let mut counts := {}
  for (pre,args) in contexts do
    let seen := pre.filterMap fun | .borrow v .. => some v | _ => none
    for returns in returnOptions do
      let posts : List (List Stmt) := if returns.isEmpty then
        [[], [.access [0] .R], [.access [0,0] .W, .access [0] .R]]
        else upTo (postUses seen returns ++ [.access [0,0] .W, .access [0,1] .W, .move [0,0]]) 2
      let bodies := if returns.isEmpty then upTo ops 2 else upTo (accs 2) 1 ++ refilled ++ aliasBodies
      let stages := if returns.isEmpty then fullSteps else [[], [.mutArg 0, .move [0,1]]]
      for post in posts do
        for body in bodies do
          for moved in [[], [[0,0]], [[0]], [[0,0],[0,1]]] do
            let pg : Prog := {pre, args, post, body, moved, returns}
            for steps in stages do counts ← checkStaged pg steps counts
  report "staged calls" counts
  if counts.splits == 0 then fail "missing partial-move witness"

def main (args : List String) : IO Unit := do
  searchRefills
  searchAliases
  searchStaged
  if args == ["rules"] then return
  let mut counts := {}
  let pres := prefixes [0, 1]
  for seen in (pres.map Prod.snd).eraseDups do
    let scopedCalls := calls seen
    for (pre, scope) in pres do
      if scope != seen then continue
      for returns in (if pre.length ≤ 1 then returnOptions else [[]]) do
        let inputs := if returns.isEmpty then scopedCalls else
          scopedCalls.filter fun (body,actuals) => actuals.length == 2 && body.length ≤ 1
        for post in upTo (postUses seen returns) 2 do
          for (body, actuals) in inputs do
            let pg : Prog := {pre, body, args := actuals, post, returns}
            counts ← checkStaged pg [] counts
  report "programs" counts
