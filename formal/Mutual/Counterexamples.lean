import Mutual.Model

/-! Counterexamples to dropping the equivalence conditions and regression cases for view loans. -/

namespace Mutual

/-- `f(&x, &mut x)`: the inline code reads then writes `x`, the call rejects the overlapping slots. -/
theorem need_slotsDisjoint :
    let pg : Prog := { pre := [], body := [⟨0, [], .R⟩, ⟨1, [], .W⟩],
                       args := [.place [0], .place [0]], post := [] }
    wellFormed pg = true ∧ slotsDisjoint pg = false ∧ viewArgsLiveOut pg = true ∧ inlineOk pg = true ∧ callOk pg = false := by
  decide

/-- A view passed to the call and dead inside it: the inline code is fine, the call rejects. -/
theorem need_viewArgsLiveOut :
    let pg : Prog := { pre := [.borrow 0 [0] .R], body := [⟨0, [], .R⟩, ⟨0, [], .W⟩],
                       args := [.place [0], .view 0], post := [] }
    wellFormed pg = true ∧ viewArgsLiveOut pg = false ∧ slotsDisjoint pg = true ∧ inlineOk pg = true ∧ callOk pg = false := by
  decide

theorem exclusive_view_two_slots :
    let pg : Prog := ⟨[.borrow 0 [0] .W], [⟨0, [], .W⟩, ⟨1, [], .W⟩], [.view 0, .view 0], []⟩
    wellFormed pg = true ∧ (callOk pg, runtimeOk pg, slotsDisjoint pg) = (false, false, false) := by
  decide

theorem readonly_view_write :
    let pg : Prog := ⟨[.borrow 0 [0] .R], [⟨0, [], .W⟩], [.view 0], []⟩
    wellFormed pg = true ∧ (callOk pg, runtimeOk pg, inlineOk pg) = (false, false, false) := by
  decide

theorem view_scope :
    let decl := Stmt.borrow 0 [0] .R
    wellFormed ⟨[decl], [], [], [decl]⟩ = false ∧
    wellFormed ⟨[.use 0, decl], [], [], []⟩ = false ∧
    wellFormed ⟨[], [], [.view 0], [decl]⟩ = false ∧
    wellFormed ⟨[], [], [], [.use 0, decl]⟩ = false ∧
    wellFormed ⟨[], [], [], [decl, .use 0]⟩ = true := by
  decide

end Mutual
