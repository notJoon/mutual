import Mutual.Model
import Mutual.LinearLoop

/-! Counterexamples and verdict pairs for view loans and linear obligations. -/

namespace Mutual

/-- `f(&x, &mut x)`: inlining reads then writes. The call rejects overlapping slots. -/
theorem need_slotsDisjoint :
    let pg : Prog := { pre := [], body := [⟨0, [], .R⟩, ⟨1, [], .W⟩],
                       args := [.place [0], .place [0]], post := [] }
    wellFormed pg ∧ slotsDisjoint pg = false ∧ viewArgsLiveOut pg ∧
      inlineOk pg ∧ callOk pg = false := by decide

/-- A view passed to the call and dead inside it: the inline code is fine, the call rejects. -/
theorem need_viewArgsLiveOut :
    let pg : Prog := { pre := [.borrow 0 [0] .R], body := [⟨0, [], .R⟩, ⟨0, [], .W⟩],
                       args := [.place [0], .view 0], post := [] }
    wellFormed pg ∧ viewArgsLiveOut pg = false ∧ slotsDisjoint pg ∧
      inlineOk pg ∧ callOk pg = false := by decide

/-- At the move, a live shared loan is hit. If the body also stores the value
    back, that store alone suffices to reject the read-only move summary. -/
theorem need_moveW :
    let pg : Prog := {
      pre := [.borrow 0 [0,0] .R], body := [⟨0,[0],.move⟩],
      args := [.place [0]], post := [.use (.caller 0)]}
    let restored := { pg with body := pg.body ++ [⟨0, [0], .W⟩] }
    wellFormed pg = false ∧ summarize pg.body = [⟨0, [0], .W⟩] ∧
      callWithEffect pg moveAsRead = true ∧ runtimeOk pg [] = false ∧
      callOk pg = false ∧ wellFormed restored ∧ callWithEffect restored moveAsRead = false := by
  decide

/-- A loan on p.b stays live while p.a is moved and restored through slot 0. -/
theorem need_movePath :
    let pg : Prog := {
      pre := [.borrow 0 [0,1] .R], body := [⟨0,[0],.move⟩, ⟨0,[0],.W⟩],
      args := [.place [0]], post := [.use (.caller 0)]}
    wellFormed pg = true ∧ viewArgsLiveOut pg = true ∧ slotsDisjoint pg = true ∧
      summarize pg.body = [⟨0, [0], .W⟩] ∧ inlineOk pg = true ∧ callOk pg = true ∧
      callWithEffect pg moveAtRoot = false := by
  decide

/-- After last use of the exclusive local view (slot 0), slot 1 reads the
    original owner. The block then aborts, so the normal-return check never runs. -/
theorem need_liveHole :
    let origins := fun (_ : Nat) => [[0]]
    let body : List BodyAcc := [⟨0, [0], .move⟩, ⟨1, [], .R⟩]
    checkRefills origins false true {} body = false ∧
    checkRefills origins false false {} body = true ∧
    checkRefills origins true false {} body = false ∧
    readsUninit (fun _ => [0]) [] body = true := by decide

/-- One runtime choice persists from the move to the store. An independently
    empty owner stays empty, and a hole on a different view keeps its identity. -/
theorem refill_one_origin :
    let body : List BodyAcc := [⟨0,[0],.move⟩, ⟨0,[],.W⟩]
    checkRefills (fun _ => [[0],[1]]) true true {} body = true ∧
    execBody (fun _ => [0]) [[1]] body = some [[1]] ∧
    execBody (fun _ => [1]) [[0]] body = some [[0]] ∧
    ((Holes.mk [(0,[0]), (1,[0])] []).step ⟨0,[],.W⟩).may = [(1,[0])] := by decide

theorem linear_refill_definite :
    let moved := (Holes.mk [(0,[])] [(0,[])])
    let store : List BodyAcc := [⟨0,[],.linearStore⟩]
    (moved.join {}).may.contains (0,[]) = true ∧
    checkRefills (fun _ => [[0]]) true true (moved.join {}) store = false ∧
    checkRefills (fun _ => [[0]]) true true (moved.join moved) store = true := by decide

private def title (write : Path) : Prog :=
  { pre := [], args := [.place [0]], body := [], returns := [.field (.field (.slot 0) 0) 0],
    post := [.access write .W, .readResult 0 []] }

/-- Widen only the result loan; reads through the view still go to the title. -/
private def opaqueResultOk (pg : Prog) :=
  let roots := (summarizeRet pg.returns).map fun origins => origins.map fun (s,_) => retPlace pg (s,[])
  !violates (wrapAt pg roots (resultPlaces pg) (sumMid pg (summarize pg.body)))

theorem need_retPrecise :
    let sibling := title [0,1]
    let same := title [0,0,0]
    summarizeRet sibling.returns = [[(0,[0,0])]] ∧
      opaqueResultOk sibling = false ∧ callOk sibling ∧ inlineOk sibling ∧
      callOk same = false ∧ inlineOk same = false ∧ opaqueResultOk same = false ∧
      callOk {same with post := same.post.reverse} := by decide

/-- The first component may point to either field. Using only the second
    component leaves both fields available after the call. -/
theorem ret_components :
    let field := fun i => ReturnView.field (.slot 0) i
    let pg := {title [0,1] with returns := [.choice (field 0) (field 1), field 2]}
    callOk pg = false ∧ callOk {pg with post := [.access [0,0] .W, .readResult 0 []]} = false ∧
      callOk {pg with post := [.access [0,1] .W, .readResult 1 []]} ∧
      callOk {pg with post := [.readResult 2 []]} = false ∧
      callOk {pg with returns := [.slot 1], post := []} = false := by decide

/-- Slots 0 and 2 resolve to the same parent. Creating its loan twice would
    keep the parent live across the intervening loan through the owner. -/
theorem need_resultPlaces_eraseDups :
    let pg : Prog := {
      pre := [.borrow 0 [0] .W], args := [.view 0, .place [0], .view 0],
      body := [], post := [], returns := [.choice (.slot 0) (.choice (.slot 1) (.slot 2))]}
    let raw := (summarizeRet pg.returns).map (List.map (retPlace pg))
    callOk pg ∧ violates (wrapAt pg raw (resultPlaces pg) (sumMid pg [])) := by decide

private def setter : Prog :=
  { pre := [], body := [⟨0,[0],.W⟩], args := [.place [0]], post := [] }

/-- The former whole-place shared reservation, from formation to activation. -/
private def earlyIntervalOk (pg : Prog) (p : Path) (mode : Mode) :=
  let t := slotTag pg 0
  !violates [.create t (base pg 0) .R, .acc none p mode, .touch t]

theorem need_lateFormation :
    let steps := [ArgStep.mutArg 0, .owner [0,1] .W]
    earlyIntervalOk setter [0,1] .W = false ∧ callOk setter steps = true ∧
      inlineOk (evaluated setter steps) = true := by decide

/-- The shared interval permits the owner read. The existing exclusive parent
    stays live until the body writes through it, in both the call and inline traces. -/
theorem need_lateFormation_view :
    let pg := { setter with pre := [.borrow 0 [0] .W], args := [.view 0] }
    let steps := [ArgStep.mutArg 0, .owner [0,0] .R]
    earlyIntervalOk pg [0,0] .R = true ∧ callOk pg steps = false ∧
      inlineOk (evaluated pg steps) = false := by decide

theorem argMove_entry :
    let moved := [ArgStep.mutArg 0, .move [0,0]]
    let atCall := {evaluated setter moved with moved := [[0,0]]}
    checkStorage setter [] [] (argStorage moved) = some [[0,0]] ∧
      noStoreMoved atCall = false ∧ inlineOk atCall = true ∧ callOk setter moved = false ∧
      callOk setter [.mutArg 0, .move [0,1]] = true := by decide

theorem need_noStoreMoved :
    let pg := { setter with moved := [[0,0]], post := [.access [0] .R] }
    wellFormed pg = true ∧ viewArgsLiveOut pg = true ∧ slotsDisjoint pg = true ∧
    noStoreMoved pg = false ∧ inlineOk pg = true ∧ callOk pg = false := by decide

end Mutual

namespace Mutual.Linear.CFG

set_option maxRecDepth 8192

private def t : Place := ⟨0, []⟩
private def b : Place := ⟨1, []⟩
private def createTx := Command.stmt (.store t (.fresh .token))
private def consumeTx := Command.stmt (.consume t)
private def updateTx := (program [.token] (.seq createTx (.seq createTx consumeTx))).1
private def missingElse := (program [.token] (.seq createTx (.branch consumeTx .skip))).1

/-- The old token is released by the store. The final consume sees the new ID. -/
theorem need_overwrite :
    accepts updateTx .tokens = false ∧
    accepts updateTx .tokens {overwrite := false} = true ∧
    (explore updateTx 12 0 {}).map (fun (f,w) =>
      (f, w.next, countToken 0 w.dropped, countToken 0 w.consumed, countToken 1 w.consumed)) =
      [(.returned, 2, 1, 0, 1)] := by decide +kernel

theorem need_scopeEnd :
    accepts missingElse .tokens = false ∧
    accepts missingElse .tokens {scopeEnd := false} = true ∧
    (explore missingElse 12 0 {}).map (fun (f,w) =>
      (f, countToken 0 w.consumed, countToken 0 w.dropped)) =
      [(.returned, 1, 0), (.returned, 0, 1)] := by decide +kernel

private def transferTy : Ty := .record .linear false 1 fun _ => .box
private def transferEnv := [transferTy, Ty.box]
private def buf : Place := ⟨0,[0]⟩
private def takeBuf := (program transferEnv
  (.seq (.stmt (.store t (.fresh transferTy))) (.stmt (.store b (.place buf))))).1

/-- Example 5 loses the nominal obligation. The affine buffer contains no token.
    Both the abandoned record header and the moved buffer reach implicit release. -/
theorem need_fieldMove :
    accepts takeBuf .tokens = false ∧ accepts takeBuf .tokens {fieldMove := false} = true ∧
    (explore takeBuf 12 0 {}).map (fun (f,w) =>
      (f, w.next, w.dropped.any (·.loc == localLoc 0), w.dropped.any (·.loc == localLoc 1))) =
      [(.returned, 0, true, true)] := by decide +kernel

private def firstItem (n : Nat) (exit : Command) :=
  program [] (.forIn true n (.seq (.stmt (.consume ⟨0,[]⟩)) exit))

private def verdicts (p : Graph × Owners) (r : Rules := {}) :=
  (accepts p.1 .tokens r, accepts p.1 (.roots p.2) r)

private def balances (g : Graph) :=
  (explore g 20 0 {}).map fun (f,w) =>
    (f, w.next, countToken 0 w.consumed, countToken 1 w.dropped)

abbrev losesSecondToken (exit : Command) : Prop :=
  let p := firstItem 2 exit
  verdicts p = (false,false) ∧ verdicts p {dropRest := false} = (true,true) ∧
    balances p.1 = [(.returned,2,1,1)]

theorem need_forBreak : losesSecondToken .brk := by decide +kernel
theorem need_forReturn : losesSecondToken .ret := by decide +kernel

theorem singleton_earlyExit :
    verdicts (firstItem 1 .brk) = (true,true) ∧
    verdicts (firstItem 1 .ret) = (true,true) := by decide +kernel

private def affineExit (exit : Command) := program [] (.forIn false 2 exit)

private def affineResult (g : Graph) :=
  (explore g 20 0 {}).map fun (f,w) =>
    (f, w.next, w.dropped.countP (fun (c : Cell) => !c.loc.place.path.isEmpty))

theorem affine_dropRest :
    let b := affineExit .brk
    let r := affineExit .ret
    verdicts b = (true,true) ∧ verdicts r = (true,true) ∧
      affineResult b.1 = [(.returned,0,1)] ∧ affineResult r.1 = [(.returned,0,1)] := by
  decide +kernel

theorem for_exhausted :
    let p := firstItem 3 .cont
    verdicts p = (true,true) ∧ (explore p.1 30 0 {}).map (fun (f,w) =>
      (f, w.consumed.reverse.map Cell.value, w.dropped.any (fun (c : Cell) => c.token))) =
      [(.returned,[0,1,2],false)] := by decide +kernel

private def useArray (twice : Bool) :=
  let t := arrayTy true 1
  let src : Place := ⟨0,[]⟩
  let drain := Command.forIn true 1 (.stmt (.consume ⟨1,[]⟩)) (some src)
  program [t] (.seq (.stmt (.store src (.fresh t))) (if twice then .seq drain drain else drain))

theorem for_moves_source :
    verdicts (useArray false) = (true,true) ∧ verdicts (useArray true) = (false,false) := by
  decide +kernel

private def staleLoop := program [.token]
  (.seq createTx (.loop (.seq consumeTx (.branch .brk .cont))))

theorem need_backEdge :
    verdicts staleLoop = (false,false) ∧
      (explore staleLoop.1 18 0 {}).any (fun (_,w) => w.badRead) = true := by decide +kernel

private def freshLoop := program [.token]
  (.loop (.seq createTx (.seq consumeTx (.branch .cont .brk))))

theorem fresh_backEdge : verdicts freshLoop = (true,true) := by decide +kernel

private def history : Nat → List Cell
  | 0 => []
  | n+1 => ⟨⟨localLoc 0,true⟩, Int.ofNat n⟩ :: history n

private def atHead (n : Nat) : World := {next := n, consumed := history n}

/-- Select an actual successor of the compiled example. -/
private theorem before (pc i : Nat) (edge : (freshLoop.1[pc]?.getD [])[i]? = some e)
    (guarded : enabled e w) (jump : e.dest = some dst)
    (tail : Path freshLoop.1 dst (execOps e.ops w) f v) :
    Path freshLoop.1 pc w f v :=
  .next (List.mem_of_getElem? edge) guarded jump tail

private theorem oneIteration (n : Nat) (tail : Path freshLoop.1 5 (atHead (n+1)) f v) :
    Path freshLoop.1 2 (atHead n) f v := by
  apply before 2 0 rfl rfl rfl
  apply before 7 0 rfl rfl rfl
  exact before 6 0 rfl rfl rfl tail

private theorem iterations (n extra : Nat) :
    Path freshLoop.1 2 (atHead n) .returned (atHead (n + extra + 1)) := by
  induction extra generalizing n with
  | zero =>
    apply oneIteration
    apply before 5 1 rfl rfl rfl
    apply before 4 0 rfl rfl rfl
    change Path freshLoop.1 1 (atHead (n+1)) .returned (atHead (n+1))
    exact Path.stop (g := freshLoop.1) (pc := 1) (w := atHead (n+1))
      (List.mem_of_getElem? (i := 0) rfl) rfl rfl
  | succ extra ih =>
    apply oneIteration
    apply before 5 0 rfl rfl rfl
    apply before 3 0 rfl rfl rfl
    rw [show n + (extra+1) + 1 = (n+1) + extra + 1 by omega]
    exact ih (n+1)

/-- The same accepted syntax has normal runs with arbitrarily many fresh IDs. -/
theorem fresh_iterations (n : Nat) :
    ∃ w, Path freshLoop.1 0 {} .returned w ∧ w.next = n+1 ∧
      ∀ i < w.next, countToken i w.consumed = 1 ∧ countToken i w.dropped = 0 := by
  have path : Path freshLoop.1 0 {} .returned (atHead (n+1)) := by
    apply before 0 0 rfl rfl rfl
    simpa using iterations 0 n
  have ok := congrArg Prod.fst fresh_backEdge
  have sound := linear_sound freshLoop.1 .tokens (by simpa [verdicts] using ok) path
  exact ⟨_, path, rfl, fun i hi => ⟨(sound.2 i hi).2.1 rfl,(sound.2 i hi).1⟩⟩

end Mutual.Linear.CFG
