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

def borrows : List Stmt :=
  [0, 1].flatMap fun v => places.flatMap fun p => modes.map fun m => .borrow v p m

def argChoices : List Arg := places.map .place ++ [.view 0, .view 1]

def accs (n : Nat) : List Acc :=
  (List.range n).flatMap fun s => rels.flatMap fun r => modes.map fun m => ⟨s, r, m⟩

def calls : List (List Acc × List Arg) :=
  [1, 2].flatMap fun n =>
    (upTo argChoices n).filter (·.length == n) |>.flatMap fun args =>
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
  for pre in upTo borrows 2 do
    for post in upTo [Stmt.use 0, .use 1] 2 do
      for (body, args) in calls do
        let pg : Prog := { pre, body, args, post }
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
