import Mutual.Model
import Mutual.Linear

/-! Counterexamples and verdict pairs for view loans and linear obligations. -/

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

/-- At the move, a live shared loan is hit. If the body also stores the value
    back, that store alone suffices to reject the read-only move summary. -/
theorem need_moveW :
    let pg : Prog := ⟨[.borrow 0 [0, 0] .R], [⟨0, [0], .move⟩], [.place [0]], [.use 0]⟩
    let restored := { pg with body := pg.body ++ [⟨0, [0], .W⟩] }
    wellFormed pg = false ∧ summarize pg.body = [⟨0, [0], .W⟩] ∧
      callWithEffect pg moveAsRead = true ∧ runtimeOk pg = false ∧
      callOk pg = false ∧ wellFormed restored = true ∧ callWithEffect restored moveAsRead = false := by
  decide

/-- A loan on p.b stays live while p.a is moved and restored through slot 0. -/
theorem need_movePath :
    let pg : Prog := ⟨[.borrow 0 [0, 1] .R], [⟨0, [0], .move⟩, ⟨0, [0], .W⟩], [.place [0]], [.use 0]⟩
    wellFormed pg = true ∧ viewArgsLiveOut pg = true ∧ slotsDisjoint pg = true ∧
      summarize pg.body = [⟨0, [0], .W⟩] ∧ inlineOk pg = true ∧ callOk pg = true ∧
      callWithEffect pg moveAtRoot = false := by
  decide

example :
    let take : BodyAcc := ⟨0, [0], .move⟩
    let put : BodyAcc := ⟨0, [0], .W⟩
    summarize [⟨0, [], .move⟩] = [⟨0, [], .W⟩] ∧
    restoresMoves [take, ⟨1, [0], .W⟩] = false ∧
    restoresMoves [take, ⟨0, [], .W⟩] = false ∧
    restoresMoves [take, ⟨0, [0], .R⟩, put] = false ∧
    restoresMoves [take, ⟨0, [1], .R⟩, put] = true := by decide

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

namespace Mutual.Linear

private def t : Place := ⟨0, []⟩
private def b : Place := ⟨1, []⟩
private def createTx := Stmt.store t (.fresh .token)
private def updateTx := statements [createTx, createTx, .consume t]
private def missingElse := statements [createTx, .branch (.consume t) .skip]

/-- The old token is released by the store. The final consume sees the new ID. -/
theorem need_overwrite :
    accepts [.token] updateTx = false ∧
    accepts [.token] updateTx {overwrite := false} = true ∧
    (executions [.token] updateTx).map (fun (f,w) =>
      (f, w.next, countToken 0 w.dropped, countToken 0 w.consumed, countToken 1 w.consumed)) =
      [(.returned, 2, 1, 0, 1)] := by decide

theorem need_scopeEnd :
    accepts [.token] missingElse = false ∧
    accepts [.token] missingElse {scopeEnd := false} = true ∧
    (executions [.token] missingElse).map (fun (f,w) =>
      (f, countToken 0 w.consumed, countToken 0 w.dropped)) =
      [(.returned, 1, 0), (.returned, 0, 1)] := by decide

private def transferTy : Ty := .record .linear false 1 fun _ => .box
private def transferEnv := [transferTy, Ty.box]
private def buf : Place := ⟨0,[0]⟩
private def takeBuf := statements [.store t (.fresh transferTy), .store b (.place buf)]

/-- Example 5 loses the nominal obligation. The affine buffer contains no token.
    Both the abandoned record header and the moved buffer reach implicit release. -/
theorem need_fieldMove :
    accepts transferEnv takeBuf = false ∧ accepts transferEnv takeBuf {fieldMove := false} = true ∧
    (executions transferEnv takeBuf).map (fun (f,w) =>
      (f, w.next, w.dropped.any (·.loc == localLoc 0), w.dropped.any (·.loc == localLoc 1))) =
      [(.returned, 0, true, true)] := by decide

example : accepts [.token] (statements [createTx, .consume t, createTx, .consume t]) = true := by
  decide
example : accepts [.token,.token] (statements [createTx, .store b (.place t), createTx,
    .consume b, .consume t]) = true := by decide
/-- The permitted full pattern closes the root without a call to consume. -/
example :
    let unpacked := statements [.store t (.fresh transferTy), .unpack t [1]]
    accepts transferEnv unpacked = true ∧
    (executions transferEnv unpacked).map (fun (f,w) => (f,w.consumed.length)) = [(.returned,0)] := by
  decide
example : accepts [.token] (statements [createTx, .branch (.consume t) (.consume t)]) = true := by
  decide
example : accepts [.token] (statements [createTx, .branch .abort (.consume t)]) = true := by decide

private def pair (g : Mutual.Grades.Grade) (a b : Ty) : Ty :=
  .record g false 2 fun i => if i == 0 then a else b

private def txPair := pair .linear .token .int
private def txEnv := [txPair, Ty.token, Ty.int]
private def openPair := statements [.store t (.fresh txPair), .readCopy ⟨0,[1]⟩, .unpack t [1,2]]

example : accepts txEnv openPair = false ∧
    accepts txEnv (.seq openPair (.consume b)) = true := by decide
example : accepts txEnv (statements [.store t (.fresh txPair), .unpack t [1], .abort]) = false := by
  decide
example : accepts [] (.discard (.fresh .token)) = false ∧
    accepts [] (.seq .abort (.discard (.fresh .token))) = true := by decide
example : accepts [.token] (.block [.token] (statements [.store b (.fresh .token), .ret])) = false ∧
    accepts [.token] (.block [.token] (statements [.store b (.fresh .token), .abort])) = true := by
  decide
example : accepts [.token] (statements [createTx, .branch (.consume t) .skip, .consume t]) = false ∧
    accepts [.token] (statements [createTx, .branch .ret (.consume t)]) = false := by decide

private def affinePair := pair .affine .box .int
private def partialMove := statements [.store t (.fresh affinePair), .store b (.place buf)]

example : accepts [affinePair,.box] (.seq partialMove (.readCopy ⟨0,[1]⟩)) = true ∧
    accepts [affinePair,.box] (.seq partialMove (.discard (.place t))) = false ∧
    accepts [affinePair,.box] (.seq partialMove (.seq (.store buf (.place b)) (.discard (.place t)))) =
      true := by decide
example : accepts [affinePair,affinePair] (statements [.store t (.fresh affinePair),
    .store b (.place t), .store buf (.fresh .box)]) = false := by decide
example : accepts [.token] (statements [createTx, .consume t, .consume t, .abort]) = false := by decide

-- Falling out of the inner block must check its locals before the following abort.
example : accepts [] (.seq (.block [.token] createTx) .abort) = false := by decide

-- A generic instance propagates the field grade. The same non-generic declaration is invalid.
example :
    let wrap := fun generic => Ty.record .affine generic 1 fun _ => .token
    (wrap true).grade = .linear ∧ (wrap true).formed = true ∧ (wrap false).formed = false := by
  decide

end Mutual.Linear
