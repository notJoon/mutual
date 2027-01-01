import Mutual.Grades

/-! Exhaustive check of the grade conjectures on bounded, well-scoped types. -/

open Mutual.Grades

private def env : Env :=
  [⟨.linear, 0, []⟩, ⟨.copy, 1, [.var 0]⟩, ⟨.affine, 1, [.var 0]⟩, ⟨.linear, 1, [.var 0]⟩,
    ⟨.copy, 1, []⟩]

private def types (n : Nat) : Nat → List (Ty n)
  | 0 => [.unit, .int, .bool, .nominal 0 Fin.elim0] ++ (List.finRange n).map Ty.var
  | d+1 =>
    let xs := types n d
    types n 0 ++ xs.flatMap (fun a =>
      [.box a, .shared a, .exclusive a] ++
      [1, 2, 3, 4].map (fun id => .nominal id (fun _ : Fin 1 => a)) ++
      xs.flatMap fun b => [.pair a b, .arrow a b]) ++ (types (n+1) d).map Ty.all

private def constraints : List Constraint :=
  [Numeric.none, .comparable, .integer].flatMap fun num =>
    [Usage.copy, .unrestricted, .any].flatMap fun u => [⟨num, u, .any⟩, ⟨num, u, .viewFree⟩]

private def grades := [Grade.copy, .affine, .linear]
private def assignments : List (Fin 2 → Grade) :=
  grades.flatMap fun a => grades.map fun b i => if i == 0 then a else b

def main : IO Unit := do
  let mut checked := 0
  let mut deep := 0
  let mut substitutions := 0
  let small := types 1 1
  let mut increases := 0
  -- Closed monotypes of depth one, including owned and hidden linear components.
  let targets := (types 0 1).filter fun t => match t with
    | .all _ => false
    | _ => (info env Fin.elim0 t).formed
  let mut openCases := 0
  for (t, parent) in (types 2 1).flatMap (fun t => grades.map (t, ·)) do
    for pending in assignments do
      let some next := solveOpen env parent pending t | continue
      for actual in assignments do
        unless decide (actual 0 ≤ next 0 ∧ actual 1 ≤ next 1) do continue
        unless decide (gradeWith env actual t ≤ parent) do
          throw (IO.userError "lost a propagated grade constraint")
        openCases := openCases + 1
  IO.println s!"{openCases} final grade assignments after open solutions"
  for (c, captured) in constraints.flatMap (fun c => [(c,false), (c,true)]) do
    let m : Meta := ⟨c, captured⟩
    for t in targets do
      let g := (info env Fin.elim0 t).grade
      let accepted := (solve env Fin.elim0 m t).isSome
      let persisted := (solve env Fin.elim0 m.clamp t).isSome
      if accepted && !decide (g ≤ m.grade) then
        increases := increases + 1
        unless !captured && c.bound == .linear && g == .linear do
          throw (IO.userError "bounded meta grade increased")
      if persisted && !decide (g ≤ m.grade) then throw (IO.userError "REPL grade increased")
      if captured && accepted != (satisfies env Fin.elim0 t c && g == .copy && !holdsView t) then
        throw (IO.userError "capture recheck")
  unless increases > 0 do throw (IO.userError "missing unclamped counterexample")
  let solves := 2 * constraints.length * targets.length
  IO.println s!"{solves} meta/solution pairs, {increases} unclamped Affine to Linear resolutions"
  for c in constraints do
    let ctx := fun _ : Fin 1 => c
    for t in types 1 2 do
      let x := info env ctx t
      unless x.formed do continue
      checked := checked + 1
      if x.grade == .copy then
        if linearPart env true ctx t then deep := deep + 1
        if linearPart env false ctx t then throw (IO.userError "Copy with an owned Linear field")
      if satisfies env ctx t dataParam && hasView t then throw (IO.userError "ViewFree with a view")
      if satisfies env ctx t captureParam != (x.grade == .copy) then
        throw (IO.userError "capture bound")
    let formed := small.filter fun ty => (info env ctx ty).formed
    for arg in formed.filter (satisfies env ctx · c) do
      for body in formed do
        let before := info env ctx body
        let after := info env ctx (subst (fun _ => arg) body)
        substitutions := substitutions + 1
        unless decide (after.grade ≤ before.grade) && after.formed &&
            (!before.viewFree || after.viewFree) do
          throw (IO.userError "substitution")
  IO.println s!"{checked} formed type/context pairs, {substitutions} admissible substitutions"
  IO.println s!"{deep} Copy types with a syntactically nested Linear component"
  IO.println "0 counterexamples for grade, substitution, view and capture checks"
