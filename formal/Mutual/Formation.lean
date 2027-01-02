import Mutual.Theorems

/-! View formation for result views. Each origin of every `ret` view is formed at
    the body's end in the result mode, in the inline trace and at the call point
    alike. A `create` event hits live caller loans, so this is the formation check.
    `callOkNF` drops that check for result views and models the implementation
    that only records result loans. -/

namespace Mutual

variable (pg : Prog)

def viewBindingM (mode : Mode) (places : List (List ResultPlace)) : ViewId → ViewBinding
  | .caller v => viewBinding pg places (.caller v)
  | .component i => ⟨places[i]?.getD [], mode⟩

def stmtEvsM (mode : Mode) (places : List (List ResultPlace)) : Stmt → List Ev
  | .use v path =>
    let binding := viewBindingM pg mode places v
    binding.origins.map fun (parent,p) => .acc (some (.user v parent)) (p ++ path) binding.mode
  | st => stmtEvs pg places st

/-- Forming every origin of every result view. A choice forms both branches. -/
def formationEvs (mode : Mode) (places : List (List ResultPlace)) : List Ev :=
  (places.mapIdx fun i origins => viewLoans (.component i) ⟨origins, mode⟩).flatten

def continuationF (mode : Mode) (loans : List (List ResultPlace)) (reads := loans) :=
  formationEvs mode loans ++ pg.post.flatMap (stmtEvsM pg mode reads)

def wrapAtF (mode : Mode) (loans reads : List (List ResultPlace)) (mid : List Ev) : List Ev :=
  pg.pre.flatMap (stmtEvs pg []) ++ mid ++ continuationF pg mode loans reads

def wrapF (mode : Mode) := wrapAtF pg mode (resultPlaces pg) (resultPlaces pg)

def inlineTraceF (mode : Mode) : List Ev := wrapF pg mode (pg.effects.flatMap (inlineEvs pg))

def summaryTraceF (mode : Mode) (sum : List Acc) := wrapF pg mode (sumMid pg sum)

def runtimeTraceF (mode : Mode) (pick : List ResultPlace) :=
  let chosen := pick.map ([·])
  wrapAtF pg mode chosen chosen (runtimeMid pg pg.effects)

def inlineOkF (mode : Mode) :=
  (scopeOk pg false && bodyOk pg) && (region true pg pg.moved).isSome && !violates (inlineTraceF pg mode)

def callPrefix :=
  (scopeOk pg false && bodyOk pg) && entryOk pg (summarize pg.body) &&
    (walkStorage true (fun _ => []) pg.moved (continuationStorage pg (resultPlaces pg))).isSome

def callOkF (mode : Mode) :=
  callPrefix pg && !violates (summaryTraceF pg mode (summarize pg.body))

def runtimeOkF (mode : Mode) (pick : List ResultPlace) := !violates (runtimeTraceF pg mode pick)

/-! ## The implementation today: result loans without a formation check -/

def Ev.formsResult : Ev → Bool
  | .create (.user (.component _) _) _ _ => true
  | _ => false

def loanBrokenNF (t : Tag) (p : Path) (m : Mode) : List Ev → Bool
  | [] => false
  | e :: rest =>
    (!e.formsResult && e.hits t p m && rest.any (·.isUseOf t)) || loanBrokenNF t p m rest

def violatesNF : List Ev → Bool
  | [] => false
  | e :: rest =>
    (match e with
     | .create t p m => loanBrokenNF t p m rest
     | _ => false) || violatesNF rest

def callOkNF (mode : Mode) :=
  callPrefix pg && !violatesNF (summaryTraceF pg mode (summarize pg.body))

/-! ## Shared result views coincide with the existing model -/

theorem stmtEvsM_R (places : List (List ResultPlace)) (st : Stmt) :
    stmtEvsM pg .R places st = stmtEvs pg places st := by
  cases st with
  | use v path => cases v <;> rfl
  | _ => rfl

theorem continuationF_R (loans reads : List (List ResultPlace)) :
    continuationF pg .R loans reads = continuation pg loans reads := by
  have : stmtEvsM pg .R reads = stmtEvs pg reads := funext (stmtEvsM_R pg reads)
  simp only [continuationF, continuation, formationEvs, resultLoans, this]

theorem inlineTraceF_R : inlineTraceF pg .R = inlineTrace pg := by
  simp only [inlineTraceF, wrapF, wrapAtF, inlineTrace, wrap, wrapAt, continuationF_R]

theorem summaryTraceF_R (sum : List Acc) : summaryTraceF pg .R sum = summaryTrace pg sum := by
  simp only [summaryTraceF, wrapF, wrapAtF, summaryTrace, wrap, wrapAt, continuationF_R]

theorem runtimeTraceF_R (pick : List ResultPlace) : runtimeTraceF pg .R pick = runtimeTrace pg pick := by
  simp only [runtimeTraceF, wrapAtF, runtimeTrace, wrapAt, continuationF_R]

theorem inlineOkF_R : inlineOkF pg .R = inlineOk pg := by
  simp only [inlineOkF, inlineOk, inlineTraceF_R]

theorem callOkF_R : callOkF pg .R = callOk pg := by
  simp only [callOkF, callPrefix, callOk, stagedVerdict, evaluated, mutArgsWf, checkStorage,
    argStorage, List.all_nil, List.filterMap_nil, List.flatMap_nil, walkStorage, Option.any_some,
    checkedCall, summaryTraceF_R, Bool.true_and]

theorem runtimeOkF_R (pick : List ResultPlace) : runtimeOkF pg .R pick = runtimeOk pg pick := by
  simp only [runtimeOkF, runtimeOk, evaluated, runtimeTraceF_R]

end Mutual

namespace Mutual

/-! ## Shared result views inherit the existing theorems -/

theorem verdict_eqF_R (pg : Prog) (hlive : viewArgsLiveOut pg = true) (hdisj : slotsDisjoint pg = true)
    (hmoved : noStoreMoved pg = true) : callOkF pg .R = inlineOkF pg .R := by
  rw [callOkF_R, inlineOkF_R]
  exact verdict_eq pg hlive hdisj hmoved

theorem callOkF_runtimeOkF_R (pg : Prog) (pick : List ResultPlace) (choice : OriginChoice pg pick) :
    callOkF pg .R = true → runtimeOkF pg .R pick = true := by
  rw [callOkF_R, runtimeOkF_R]
  exact callOk_runtimeOk pg pick [] choice

/-! ## Witnesses -/

/-- The body forms `&x` while the caller's exclusive view of `x` is live and used
    afterwards. Recording the result loan without a formation check accepts this,
    and the accepted execution then breaks the caller's loan. -/
theorem lenient_unsound :
    let pg : Prog := { pre := [.borrow 1 [0] .W], args := [.place [0]], body := [],
                       returns := [.slot 0], post := [.use (.caller 1)] }
    wellFormed pg ∧ callOkNF pg .R = true ∧ callOkF pg .R = false ∧ inlineOkF pg .R = false ∧
      runtimeOkF pg .R [(none, [0])] = false := by decide

/-- A choice forms both fields in the inline code too. The verdicts agree whether the
    live caller loan covers one of the fields or neither. -/
theorem choice_forms_both :
    let ret := ReturnView.choice (.field (.slot 0) 0) (.field (.slot 0) 1)
    let pg : Prog := { pre := [.borrow 1 [0,1] .W], args := [.place [0]], body := [],
                       returns := [ret], post := [.use (.caller 1)] }
    let apart := { pg with pre := [.borrow 1 [0,2] .W] }
    wellFormed pg ∧ callOkNF pg .R = true ∧ callOkF pg .R = false ∧ inlineOkF pg .R = false ∧
      callOkF pg .W = false ∧ inlineOkF pg .W = false ∧
      callOkF apart .R = true ∧ inlineOkF apart .R = true ∧
      callOkF apart .W = true ∧ inlineOkF apart .W = true := by decide

end Mutual
