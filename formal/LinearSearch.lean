import Mutual.LinearLoop

open Mutual.Linear Mutual.Linear.CFG

private def record : Ty := .record .linear false 2 fun i => if i == 0 then .token else .int

private def atoms : List Command :=
  let t : Place := ⟨0,[]⟩
  let x : Place := ⟨1,[]⟩
  [.skip, .ret, .abort] ++ ([.store t (.fresh record), .store x (.fresh .token),
    .store ⟨2,[]⟩ (.fresh .int), .store x (.place ⟨0,[0]⟩), .consume x, .readCopy ⟨0,[1]⟩,
    .store ⟨0,[0]⟩ (.place x), .unpack t [1,2], .discard (.place x)] : List Stmt).map .stmt

private def test (env : Env) (cmd : Command) (acyclic straight : Bool) : IO (Nat × Nat × Nat) := do
  let (g,owner) := program env cmd
  let ok := accepts g
  let root := accepts g (.roots owner)
  if root && !ok then throw (IO.userError s!"root checker accepted a token rejection: {repr g}")
  if straight && root != ok then throw (IO.userError s!"straight-line mismatch: {repr g}")
  if !ok then return (0,0,0)
  let outcomes := explore g (if acyclic then g.length else 18) 0 {}
  unless outcomes.all (fun out => good out && (!acyclic || out.1 != .running)) do
    throw (IO.userError s!"unsafe execution: {repr g}, {repr outcomes}")
  return (1,(if root then 1 else 0),outcomes.length)

def main : IO Unit := do
  let mut words : List Command := [.skip]
  let mut programs := words
  for _ in [:3] do
    words := atoms.flatMap fun a => words.map (.seq a ·)
    programs := programs ++ words
  let branches := atoms.flatMap fun p => atoms.flatMap fun a => atoms.flatMap fun b =>
    atoms.map fun q => Command.seq p (.seq (.branch a b) q)
  let loops : List Command := [.skip, .stmt (.store ⟨0,[]⟩ (.fresh .token)),
    .stmt (.consume ⟨0,[]⟩), .brk, .cont, .ret, .abort]
  let bodies := loops.flatMap fun a => loops.flatMap fun b => [Command.seq a b, .branch a b]
  let cyclic := bodies.flatMap fun b => [([Ty.token], Command.loop b),
    ([], .forIn true 1 b), ([], .forIn true 2 b), ([], .forIn false 2 b)]
  for (acyclic, batch) in [(true,(programs ++ branches).map ([record,.token,.int], ·)),
                            (false,cyclic)] do
    let mut accepted := 0
    let mut roots := 0
    let mut paths := 0
    for ((env, cmd), i) in batch.zipIdx do
      let (a,r,p) ← test env cmd acyclic (acyclic && i < programs.length)
      accepted := accepted + a
      roots := roots + r
      paths := paths + p
    IO.println <| s!"{batch.length} programs, {accepted} token accepts, {roots} root accepts, " ++
      s!"{paths} executions/prefixes, 0 counterexamples"
