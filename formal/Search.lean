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

structure Check where
  name : String
  count : Nat := 0
  first : Option Prog := none
  deriving Inhabited

def Check.record (c : Check) (pg : Prog) : Check :=
  { c with count := c.count + 1, first := c.first <|> some pg }

def searchRules : IO Unit := do
  let mut holes := 0
  let mut accepted := 0
  let mut death := 0
  let mut calls := 0
  let mut executions := 0
  let mut splits := 0
  let mut eager := 0
  let mut writes := 0
  let ops := (List.range 2).flatMap fun s => rels.flatMap fun p =>
    [BodyOp.R, .move, .W, .linearStore].map fun op => (⟨s,p,op⟩ : BodyAcc)
  for body in upTo ops 3 do
    for normal in [true, false] do
      let origins := fun (s : Nat) => if s == 0 then [[0],[1]] else [[0]]
      let ok := checkRefills origins normal true {} body
      for choice in origins 0 do
        holes := holes + 1
        let bad := readsUninit (fun s => if s == 0 then choice else [0]) [] body
        if ok then accepted := accepted + 1
        if ok && bad then throw (IO.userError s!"refill: {repr (body,normal,choice)}")
        if bad && checkRefills origins normal false {} body then death := death + 1
  let aliases := upTo (ops.filter (·.path.isEmpty)) 3
  for body in aliases do
    let pg : Prog := {pre := [], args := [.place [0],.place [0]], post := [], body}
    if inlineOk pg && executionReadsUninit pg [] then
      throw (IO.userError s!"inline uninitialized read: {repr pg}")
  let steps := upTo [ArgStep.reserve 0, .reserve 1, .owner [0,0] .R, .owner [0,0] .W] 2
  let contexts : List (List Stmt × List Arg) := [
    ([], [.place [0], .place [0,0]]), ([], [.place [0], .place [1]]),
    ([.borrow 0 [0] .W], [.view 0, .place [1]]),
    ([.borrow 0 [0] .R], [.view 0, .place [0]])]
  for (pre,args) in contexts do
    for post in [[], [.access [0] .R], [.access [0,0] .W, .access [0] .R]] do
      for body in upTo ops 2 do
        for moved in [[], [[0,0]], [[0]], [[0,0],[0,1]]] do
          let pg : Prog := {pre, post, body, args, moved}
          if bodyOk pg && callWithEffect pg moveAsRead && !runtimeOk pg then
            throw (IO.userError s!"restoring store missing from summary: {repr pg}")
          let direct := inlineOk pg
          let call := callOk pg
          let side := slotsDisjoint pg && viewArgsLiveOut pg
          if direct && executionReadsUninit pg moved then
            throw (IO.userError s!"inline uninitialized read: {repr pg}")
          if call && !direct || side && noStoreMoved pg && call != direct then
            throw (IO.userError s!"partial move: {repr pg}")
          if side && !noStoreMoved pg && direct && !call then splits := splits + 1
          for ev in steps do
            calls := calls + 1
            let run := runtimeOk pg ev
            let ok := callOk pg ev
            if ok && !run then throw (IO.userError s!"loan: {repr (pg,ev)}")
            if argsOk pg [] ev then
              if let some after := checkStorage pg pg.moved (argStorage ev) then
                let atCall := {evaluated pg ev with moved := after}
                if viewArgsLiveOut atCall && slotsDisjoint atCall && noStoreMoved atCall &&
                    ok != inlineOk atCall then
                    throw (IO.userError s!"staged verdict: {repr (pg,ev)}")
            for dead in moved.foldr (fun p sets => sets ++ sets.map (p :: ·)) [[]] do
              executions := executions + 1
              if ok && executionReadsUninit pg dead ev then
                throw (IO.userError s!"uninitialized: {repr (pg,ev,dead)}")
            if ok && !callWithReservation pg ev (some .W) then eager := eager + 1
            if callWithReservation pg ev none && !run then writes := writes + 1
  IO.println s!"refill executions {holes}, accepted {accepted}, unsafe without death check {death}"
  IO.println s!"aliased inline bodies {aliases.length}"
  IO.println <| s!"staged calls {calls}, concrete executions {executions}, " ++
    s!"partial-move splits {splits}, eager rejects {eager}, reservation hits {writes}"
  if death == 0 || splits == 0 || eager == 0 || writes == 0 then
    throw (IO.userError "missing rule witness")

def main (args : List String) : IO Unit := do
  searchRules
  if args == ["rules"] then return
  let mut checks : Array Check := #[
    {name := "callOk_runtimeOk violations"}, {name := "callOk_inlineOk violations"},
    {name := "verdict_eq violations"}, {name := "without viewArgsLiveOut"},
    {name := "without slotsDisjoint"}, {name := "inline accepts, call rejects"},
    {name := "need_moveW witnesses (refilled)"}, {name := "need_movePath witnesses (refilled)"},
    {name := "need_moveW witnesses (bodyOk false)"}]
  let mut total := 0
  let mut complete := 0
  let mut moved := 0
  let pres := prefixes [0, 1]
  for seen in (pres.map Prod.snd).eraseDups do
    let scopedCalls := calls seen
    for (pre, scope) in pres do
      if scope != seen then continue
      for post in upTo (seen.map Stmt.use) 2 do
        for (body, args) in scopedCalls do
          let pg : Prog := { pre, body, args, post }
          total := total + 1
          let formed := wellFormed pg
          unless formed == bodyOk pg do
            throw (IO.userError s!"ill-scoped search input: {repr pg}")
          if formed then complete := complete + 1
          let hasMove := body.any (·.mode == .move)
          if hasMove then moved := moved + 1
          let call := callOk pg
          let run := runtimeOk pg
          let inlined := inlineOk pg
          let live := viewArgsLiveOut pg
          let disj := slotsDisjoint pg
          let readWitness := hasMove && !run && callWithEffect pg moveAsRead
          let rootWitness := hasMove && formed && live && disj && inlined &&
            !callWithEffect pg moveAtRoot
          let hits := #[call && !run, call && !inlined, live && disj && call != inlined,
            formed && disj && call != inlined, formed && live && call != inlined,
            formed && inlined && !call, formed && readWitness, rootWitness, !formed && readWitness]
          for i in [:checks.size] do
            if hits[i]! then checks := checks.modify i (·.record pg)
  IO.println s!"programs: {total}, with moves: {moved}, well-formed: {complete}"
  for c in checks do
    IO.println s!"{c.name}: {c.count}"
    if let some pg := c.first then IO.println s!"  e.g. {repr pg}"
  if checks[6]!.count != 0 || (checks.toList.take 3).any (·.count != 0) then
    throw (IO.userError "verdict counterexample")
