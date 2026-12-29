import Mutual.Linear

open Mutual.Linear

private def atRoot (x : Nat) : Place := ⟨x, []⟩

private def record : Ty := .record .linear false 2 (fun i => if i == 0 then .token else .int)

private def atoms : List Stmt :=
  let t := atRoot 0
  let x := atRoot 1
  let y := atRoot 2
  [.skip, .ret, .abort, .store t (.fresh record), .store x (.fresh .token),
   .store y (.fresh .int), .store x (.place ⟨0,[0]⟩), .consume x, .readCopy ⟨0,[1]⟩,
   .store ⟨0,[0]⟩ (.place x), .unpack t [1,2], .discard (.place x)]

/-- Every word of length 0..3 and every prefix/then/else/suffix of one atom each. -/
def main : IO Unit := do
  let env := [record, Ty.token, Ty.int]
  let mut total := 0
  let mut accepted := 0
  let mut paths := 0
  let test := fun (s : Stmt) => do
    if !accepts env s then return (0,0)
    let outcomes := executions env s
    unless outcomes.all good do
      throw (IO.userError s!"counterexample: {repr (program env s)}, {repr outcomes}")
    return (1,outcomes.length)
  let mut words : List Stmt := [.skip]
  for _ in [:4] do
    for s in words do
      let (a,b) ← test s
      total := total + 1
      accepted := accepted + a
      paths := paths + b
    words := atoms.flatMap fun a => words.map (.seq a ·)
  for pre in atoms do
    for yes in atoms do
      for no in atoms do
        for post in atoms do
          let (a,b) ← test (statements [pre, .branch yes no, post])
          accepted := accepted + a
          paths := paths + b
          total := total + 1
  IO.println s!"{total} programs, {accepted} accepted, {paths} accepted executions, 0 counterexamples"
