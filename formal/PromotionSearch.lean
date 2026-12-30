import Mutual.Promotion

open Mutual.Grades

private def masks : List (List Nat) := [[], [0], [1], [0, 1]]

private structure Spec where
  grade : Grade
  arity : Nat
  owned : List Nat
  hidden : List Nat

private def specs : List Spec :=
  [Grade.copy, .affine, .linear].flatMap fun grade =>
    [0, 1].flatMap fun arity => masks.flatMap fun owned =>
      masks.map fun hidden => ⟨grade, arity, owned, hidden⟩

private def decl (a b d : Spec) : Decl := Id.run do
  let ref := fun i => Ty.nominal i (arity := (if i == 0 then a else b).arity) (fun _ => .unit)
  let params : List (Ty d.arity) := (List.finRange d.arity).map Ty.var
  return ⟨d.grade, d.arity, params ++ d.owned.map ref ++
    d.hidden.map (fun i => .arrow (ref i) .unit)⟩

private def candidates (env : Env) : List (List Nat) :=
  masks.filter fun ids =>
    let graded := env.zipIdx.map fun (d, i) =>
      if ids.contains i then { d with grade := .linear } else d
    [0, 1].all fun i =>
      let d := declAt env i
      let linear := ids.contains i
      let ctx := fun _ : Fin d.arity => copyDataParam
      let needsLinear := d.fields.any fun t =>
        (info graded ctx t).grade == .linear || (d.arity == 0 && linearPart graded true ctx t)
      (!initial env i || linear) && (!linear || initial env i || d.arity != 0) &&
        (!needsLinear || linear)

private def direct : Ty n := .nominal 0 Fin.elim0

def main : IO Unit := do
  let mut ok := 0
  for (a,b) in specs.flatMap (fun a => specs.map (a, ·)) do
    let env := [decl a b a, decl a b b]
    let solutions := candidates env
    for order in [[0, 1], [1, 0]] do
      match promote env order (initial env) with
      | .error _ =>
        unless solutions.isEmpty do throw (IO.userError "rejected a fixed point")
      | .ok s =>
        let ids := [0, 1].filter s
        unless solutions.contains ids && solutions.all (fun other => ids.all other.contains) do
          throw (IO.userError "result is not the least fixed point")
        if CopyChecked env [0,1] then
          for i in ids.filter (fun j => !initial env j) do
            let d := declAt env i
            if d.grade != .affine || d.arity == 0 || declOk env { d with grade := .copy } then
              throw (IO.userError "invalid promotion or promoted fields validated as Copy")
        ok := ok + 1
  let groups := specs.length ^ 2
  IO.println s!"{groups} groups, both orders: {ok} successes, {2 * groups - ok} errors"
  let tx : Decl := ⟨.linear, 0, []⟩
  let chain : Env := [tx, ⟨.affine, 1, [direct]⟩,
    ⟨.affine, 1, [.nominal 1 (fun _ : Fin 1 => .var 0)]⟩]
  for order in [[0,1,2], [0,2,1], [1,0,2], [1,2,0], [2,0,1], [2,1,0]] do
    unless (promote chain order (initial chain)).toOption.any (fun s => order.all s) do
      throw (IO.userError "transitive promotion")
  let invalid : Env := [tx, ⟨.affine, 0, [direct]⟩, ⟨.copy, 0, [.arrow direct .unit]⟩]
  for order in [[1, 2], [2, 1]] do
    match promote invalid order (initial invalid) with
    | .error i => unless order.head? == some i do throw (IO.userError "first LinearField")
    | .ok _ => throw (IO.userError "missing LinearField")
  IO.println "6 chain orders agree, 2 invalid orders report different declaration IDs"
