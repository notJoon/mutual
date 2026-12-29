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
    (upTo (places.map Arg.place ++ seen.map Arg.view) n).filter (·.length == n) |>.flatMap fun args =>
      (upTo (accs n) 2).map fun body => (body, args)

structure Check where
  name : String
  count : Nat := 0
  first : Option Prog := none
  deriving Inhabited

def Check.record (c : Check) (pg : Prog) : Check :=
  { c with count := c.count + 1, first := c.first <|> some pg }

def main : IO Unit := do
  let mut checks : Array Check := #[
    {name := "callOk_runtimeOk violations"}, {name := "callOk_inlineOk violations"},
    {name := "verdict_eq violations"}, {name := "without viewArgsLiveOut"},
    {name := "without slotsDisjoint"}, {name := "inline accepts, call rejects"},
    {name := "need_moveW witnesses (restored)"}, {name := "need_movePath witnesses (restored)"},
    {name := "need_moveW witnesses (restoresMoves false)"}]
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
          let restored := restoresMoves body
          unless wellFormed pg == restored do
            throw (IO.userError s!"ill-scoped search input: {repr pg}")
          if restored then complete := complete + 1
          let hasMove := body.any (·.mode == .move)
          if hasMove then moved := moved + 1
          let call := callOk pg
          let run := runtimeOk pg
          let inlined := inlineOk pg
          let live := viewArgsLiveOut pg
          let disj := slotsDisjoint pg
          let readWitness := hasMove && !run && callWithEffect pg moveAsRead
          let rootWitness := hasMove && restored && live && disj && inlined && !callWithEffect pg moveAtRoot
          let hits := #[call && !run, call && !inlined, live && disj && call != inlined,
            restored && disj && call != inlined, restored && live && call != inlined,
            restored && inlined && !call, restored && readWitness, rootWitness, !restored && readWitness]
          for i in [:checks.size] do
            if hits[i]! then checks := checks.modify i (·.record pg)
  IO.println s!"programs: {total}, with moves: {moved}, well-formed: {complete}"
  for c in checks do
    IO.println s!"{c.name}: {c.count}"
    if let some pg := c.first then IO.println s!"  e.g. {repr pg}"
