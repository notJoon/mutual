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

def accs (n : Nat) : List Acc :=
  (List.range n).flatMap fun s => rels.flatMap fun r => modes.map fun m => ⟨s, r, m⟩

def calls (seen : List Nat) : List (List Acc × List Arg) :=
  [1, 2].flatMap fun n =>
    (upTo (places.map Arg.place ++ seen.map Arg.view) n).filter (·.length == n) |>.flatMap fun args =>
      (upTo (accs n) 2).map fun body => (body, args)

structure Check where
  name : String
  holds : Prog → Bool

instance : Inhabited Check := ⟨⟨"", fun _ => true⟩⟩

def props : List Check := [
  ⟨"T1 soundness: callOk → runtimeOk", fun pg => !callOk pg || runtimeOk pg⟩,
  ⟨"T2 equivalence under viewArgsLiveOut, slotsDisjoint", fun pg =>
    !(viewArgsLiveOut pg && slotsDisjoint pg) || callOk pg == inlineOk pg⟩,
  ⟨"T2 without viewArgsLiveOut", fun pg => !slotsDisjoint pg || callOk pg == inlineOk pg⟩,
  ⟨"T2 without slotsDisjoint", fun pg => !viewArgsLiveOut pg || callOk pg == inlineOk pg⟩,
  ⟨"inline → call (no side conditions)", fun pg => !inlineOk pg || callOk pg⟩,
  ⟨"call → inline (no side conditions)", fun pg => !callOk pg || inlineOk pg⟩
]

def main : IO Unit := do
  let mut found : Array (Option Prog) := props.toArray.map fun _ => none
  let mut count : Array Nat := props.toArray.map fun _ => 0
  let mut total := 0
  let pres := prefixes [0, 1]
  for seen in (pres.map Prod.snd).eraseDups do
    let scopedCalls := calls seen
    for (pre, scope) in pres do
      if scope != seen then continue
      for post in upTo (seen.map Stmt.use) 2 do
        for (body, args) in scopedCalls do
          let pg : Prog := { pre, body, args, post }
          unless wellFormed pg do
            throw (IO.userError s!"ill-formed search input: {repr pg}")
          total := total + 1
          for i in [0:props.length] do
            if !(props[i]!.holds pg) then
              count := count.set! i (count[i]! + 1)
              if found[i]!.isNone then found := found.set! i (some pg)
  IO.println s!"programs: {total}"
  for i in [0:props.length] do
    IO.println s!"{props[i]!.name}: {count[i]!} counterexamples"
    if let some pg := found[i]! then
      IO.println s!"  e.g. {repr pg}"
