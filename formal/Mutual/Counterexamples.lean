import Mutual.Model

/-! Both side conditions of `verdict_eq` are needed. Found by `lake exe search`. -/

namespace Mutual

/-- `f(&x, &mut x)`: the inline code reads then writes `x`, the call rejects the overlapping slots. -/
theorem need_slotsDisjoint :
    let pg : Prog := { pre := [], body := [⟨0, [], .R⟩, ⟨1, [], .W⟩],
                       args := [.place [0], .place [0]], post := [] }
    viewArgsLiveOut pg = true ∧ inlineOk pg = true ∧ callOk pg = false := by
  decide

/-- A view passed to the call and dead inside it: the inline code is fine, the call rejects. -/
theorem need_viewArgsLiveOut :
    let pg : Prog := { pre := [.borrow 0 [0] .R], body := [⟨0, [], .R⟩, ⟨0, [], .W⟩],
                       args := [.place [0], .view 0], post := [] }
    slotsDisjoint pg = true ∧ inlineOk pg = true ∧ callOk pg = false := by
  decide

end Mutual
