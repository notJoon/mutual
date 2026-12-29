import Mutual.Grades

/-! Exhaustive check of the grade conjectures on bounded, well-scoped types. -/

open Mutual.Grades

private def env : Env :=
  [⟨.linear, 0, []⟩, ⟨.copy, 1, [.var 0]⟩, ⟨.affine, 1, [.var 0]⟩, ⟨.linear, 1, [.var 0]⟩]

private def types (n : Nat) : Nat → List (Ty n)
  | 0 => [.unit, .int, .bool, .nominal 0 Fin.elim0] ++ (List.finRange n).map Ty.var
  | d+1 =>
    let xs := types n d
    types n 0 ++ xs.flatMap (fun a =>
      [.box a, .shared a, .exclusive a] ++ [1, 2, 3].map (fun id => .nominal id (fun _ : Fin 1 => a)) ++
      xs.flatMap fun b => [.pair a b, .arrow a b]) ++ (types (n+1) d).map Ty.all

private def constraints : List Constraint :=
  [Numeric.none, .comparable, .integer].flatMap fun num =>
    [Usage.copy, .unrestricted, .any].flatMap fun u => [⟨num, u, .any⟩, ⟨num, u, .viewFree⟩]

def main : IO Unit := do
  let mut checked := 0
  let mut deep := 0
  let mut substitutions := 0
  let small := types 1 1
  for c in constraints do
    let ctx := fun _ : Fin 1 => c
    for t in types 1 2 do
      let x := info env ctx t
      unless x.formed do continue
      checked := checked + 1
      if x.grade == .copy then
        if linearPart env true ctx t then deep := deep + 1
        if linearPart env false ctx t then throw (IO.userError "Copy with an owned linear component")
      if satisfies env ctx t dataParam && hasView t then throw (IO.userError "ViewFree with a view")
      if satisfies env ctx t captureParam != (x.grade == .copy) then throw (IO.userError "capture bound")
    for arg in small do
      let x := info env ctx arg
      unless x.formed && satisfies env ctx arg c do continue
      for body in small do
        let before := info env ctx body
        unless before.formed do continue
        let result := subst (fun _ => arg) body
        let after := info env ctx result
        substitutions := substitutions + 1
        unless decide (after.grade ≤ before.grade) && after.formed && (!before.viewFree || after.viewFree) do
          throw (IO.userError "substitution")
  IO.println s!"{checked} formed type/context pairs, {substitutions} admissible substitutions"
  IO.println s!"{deep} Copy types with a syntactically nested Linear component"
  IO.println "0 counterexamples for owned components, substitution, ViewFree, formation, and capture"
