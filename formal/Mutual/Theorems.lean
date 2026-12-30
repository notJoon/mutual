import Mutual.Viol
import Mutual.Summary

/-! Loan-trace simulation and initialization safety for extraction. -/

namespace Mutual
open List

theorem Mode.clash_comm (a b : Mode) : a.clash b = b.clash a := by
  cases a <;> cases b <;> rfl

theorem Mode.clash_mono {m a b : Mode} (h : m.clash a = true) (hle : a.le b = true) :
    m.clash b = true := by
  cases m <;> cases a <;> cases b <;> simp_all [Mode.clash, Mode.le]

theorem overlap_mono₂ {b₁ x₁ r₁ b₂ x₂ r₂ : Path} (h : overlap (b₁ ++ x₁) (b₂ ++ x₂) = true)
    (h₁ : r₁ <+: x₁) (h₂ : r₂ <+: x₂) : overlap (b₁ ++ r₁) (b₂ ++ r₂) = true := by
  have := overlap_mono h h₂
  rw [overlap_comm] at this ⊢
  exact overlap_mono this h₁

@[simp] theorem viaOf_user (pg : Prog) (b : Bool) (s v : Nat) :
    actsFor (viaOf pg b s) (.user (.caller v)) = (parent pg s == some v) := by
  cases b <;> cases hp : parent pg s <;> simp [viaOf, slotTag, actsFor, hp] <;> grind

private theorem caller_hit {pg : Prog} {a b : Acc} {v p m src} (dst : Bool)
    (slot : b.slot = a.slot) (path : b.path <+: a.path) (mode : a.mode.le b.mode)
    (h : (accEv pg src a).hits (.user (.caller v)) p m) : (accEv pg dst b).hits (.user (.caller v)) p m := by
  simp only [accEv,location,Ev.hits,authorized,viaOf_user,slot,Bool.and_eq_true,
    Bool.not_eq_true',Bool.and_eq_false_iff] at h ⊢
  exact ⟨⟨h.1.1.imp_right (by grind [Mode.le_trans]),overlap_mono h.1.2 path⟩,
    Mode.clash_mono h.2 mode⟩

theorem isUseOf_user_accEv {pg : Prog} {b a v} (h : (accEv pg b a).isUseOf (.user (.caller v)) = true) :
    Arg.view v ∈ pg.args := by
  have h' : actsFor (viaOf pg b a.slot) (.user (.caller v)) = true := h
  rw [viaOf_user, beq_iff_eq] at h'
  unfold parent at h'
  split at h' <;> simp_all
  exact mem_of_getElem? (by assumption)

private theorem mem_touchViews {pg : Prog} {e} :
    e ∈ touchViews pg ↔ ∃ v, Arg.view v ∈ pg.args ∧ e = .touch (.user (.caller v)) := by
  constructor
  · intro h
    obtain ⟨x,hx,eq⟩ := mem_filterMap.mp h
    cases x <;> simp_all <;> grind
  · rintro ⟨v,hv,rfl⟩
    exact mem_filterMap.mpr ⟨_,hv,rfl⟩

theorem touchTmps_mem {pg : Prog} {s} (h : validSlot pg s = true) :
    Ev.touch (slotTag pg s) ∈ touchTmps pg :=
  mem_map_of_mem (mem_range.2 (of_decide_eq_true h))

theorem mem_touchTmps {pg : Prog} {e} (h : e ∈ touchTmps pg) : ∃ s, e = .touch (slotTag pg s) := by
  obtain ⟨s, _, rfl⟩ := mem_map.1 h
  exact ⟨s, rfl⟩

theorem mem_createEvs {pg : Prog} {l e} :
    e ∈ createEvs pg l ↔ ∃ a ∈ l, validSlot pg a.slot = true ∧ e = createOf pg a := by
  simp only [createEvs, mem_map, mem_filter]
  grind

theorem Q_tmp_use {pg : Prog} {u s} (h : u ∈ continuation pg (resultPlaces pg)) :
    u.isUseOf (slotTag pg s) = false := by
  rcases mem_append.mp h with created | post
  · obtain ⟨_,h,hm⟩ := mem_flatten.mp created
    obtain ⟨i, hi, rfl⟩ := mem_iff_getElem.mp h
    rw [getElem_mapIdx] at hm
    obtain ⟨⟨parent,_⟩,_,rfl⟩ := mem_map.mp hm
    cases parent <;> rfl
  · obtain ⟨st,_,h⟩ := mem_flatMap.mp post
    cases st <;> simp_all [stmtEvs, viewLoans, Ev.isUseOf, slotTag, actsFor] <;> grind [Ev.isUseOf, actsFor]

theorem mem_inline {pg : Prog} {e} :
    e ∈ pg.effects.flatMap (inlineEvs pg) ↔
      ∃ a ∈ pg.effects, e = accEv pg false a ∨
        ∃ v, parent pg a.slot = some v ∧ e = .touch (.user (.caller v)) := by
  simp [inlineEvs]
  simp [eq_comm]

theorem inline_use_view {pg : Prog} {u v} (hu : u ∈ pg.effects.flatMap (inlineEvs pg))
    (huse : u.isUseOf (.user (.caller v)) = true) : Arg.view v ∈ pg.args := by
  obtain ⟨a, _, rfl | ⟨w, hp, rfl⟩⟩ := mem_inline.1 hu
  · exact isUseOf_user_accEv huse
  · simp [Ev.isUseOf] at huse
    apply isUseOf_user_accEv (b := false) (a := a)
    change actsFor (viaOf pg false a.slot) (.user (.caller v)) = true
    simp [hp, huse]

theorem inline_no_create {pg : Prog} {t p m} :
    Ev.create t p m ∉ pg.effects.flatMap (inlineEvs pg) := by
  intro h
  obtain ⟨_,_,eq | ⟨_,_,eq⟩⟩ := mem_inline.mp h <;> contradiction

theorem call_no_looser (pg : Prog) (sum : List Acc) (hc : Covers pg.body sum) :
    Viol (inlineTrace pg) → Viol (summaryTrace pg sum) := by
  apply caller_transfer pg _ _ (touchViews pg)
  · intro v p m e hm hit
    obtain ⟨a,ha,rfl | ⟨_,_,rfl⟩⟩ := mem_inline.mp hm
    · obtain ⟨b,hb,slot,path,mode⟩ := hc a ha
      exact ⟨_,mem_append_left _ (mem_append_right _ (mem_map_of_mem hb)),
        caller_hit true slot path mode hit⟩
    · contradiction
  · intro v u hm use
    exact ⟨_,mem_append_left _ (mem_touchViews.mpr ⟨_,inline_use_view hm use,rfl⟩),
      by simp [Ev.isUseOf]⟩
  · intro _ _ _ _ create; exact False.elim (inline_no_create create)
  · intro _ _ _ _ create; exact False.elim (inline_no_create create)

/-- Middle of the summary trace followed by the caller suffix. -/
abbrev sumTail (pg : Prog) (sum : List Acc) : List Ev :=
  sumMid pg sum ++ continuation pg (resultPlaces pg)

theorem tail_ca {pg : Prog} {sum : List Acc} {x y z : Ev} (hx : x ∈ createEvs pg sum)
    (hy : y ∈ sum.map (accEv pg true)) (hz : z ∈ touchTmps pg) : [x, y, z] <+ sumTail pg sum := by
  have hz' : z ∈ touchTmps pg ++ (touchViews pg ++ continuation pg (resultPlaces pg)) := mem_append_left _ hz
  have := (pair_sublist_of_mem hx hy).append (singleton_sublist.2 hz')
  simpa only [sumTail, sumMid, runtimeMid, append_assoc, cons_append, nil_append] using this

private theorem runtime_cases {pg as e} (h : e ∈ runtimeMid pg as) :
    (∃ a ∈ as, validSlot pg a.slot ∧ e = createOf pg a) ∨
    (∃ a ∈ as, e = accEv pg true a) ∨ ∃ s, e = .touch (slotTag pg s) := by
  simp only [runtimeMid, mem_append, mem_createEvs, mem_map] at h
  grind [mem_touchTmps]

private theorem mid_cases {pg as e} (h : e ∈ sumMid pg as) :
    (∃ a ∈ as, validSlot pg a.slot ∧ e = createOf pg a) ∨
    (∃ a ∈ as, e = accEv pg true a) ∨ (∃ s, e = .touch (slotTag pg s)) ∨
    ∃ v, Arg.view v ∈ pg.args ∧ e = .touch (.user (.caller v)) := by
  rcases mem_append.mp h with hr | hv
  · grind [runtime_cases]
  · exact Or.inr (Or.inr (Or.inr (mem_touchViews.mp hv)))

private theorem sumMid_use_view {pg as u v} (hu : u ∈ sumMid pg as)
    (h : u.isUseOf (.user (.caller v))) : Arg.view v ∈ pg.args := by
  rcases mid_cases hu with ⟨_,_,_,rfl⟩ | ⟨a,_,rfl⟩ | ⟨_,rfl⟩ | ⟨_,_,rfl⟩
  all_goals first | exact isUseOf_user_accEv h | simp_all [Ev.isUseOf,slotTag,createOf]

private theorem sumMid_hit {pg as e t p m} (he : e ∈ sumMid pg as) (hit : e.hits t p m) :
    ∃ a ∈ as, (accEv pg true a).hits t p m = true := by
  rcases mid_cases he with ⟨a,ha,_,rfl⟩ | ⟨a,ha,rfl⟩ | ⟨_,rfl⟩ | ⟨_,_,rfl⟩
  all_goals first | exact ⟨a,ha,hit⟩ | contradiction

private theorem sumMid_create {pg as t p m} (h : Ev.create t p m ∈ sumMid pg as) :
    ∃ s ∈ as, validSlot pg s.slot ∧ Ev.create t p m = createOf pg s := by
  rcases mid_cases h with h | ⟨_,_,h⟩ | ⟨_,h⟩ | ⟨_,_,h⟩ <;> first | exact h | contradiction

private theorem tmp_hit (pg : Prog) (a b : Acc) :
    (accEv pg true b).hits (slotTag pg a.slot) (location pg a) a.mode = true ↔
      b.slot ≠ a.slot ∧ overlap (location pg a) (location pg b) ∧
        a.mode.clash b.mode := by
  simp [accEv,location,Ev.hits,authorized,actsFor,slotTag,viaOf,and_assoc]
  grind

private theorem covered_conflict {pg : Prog} {sum : List Acc} {a b : Acc}
    (hc : Covers pg.body sum) (ha : a ∈ pg.effects) (hb : b ∈ pg.effects)
    (valid : validSlot pg a.slot) (ne : b.slot ≠ a.slot)
    (ov : overlap (location pg a) (location pg b))
    (cl : a.mode.clash b.mode) : Viol (sumTail pg sum) := by
  obtain ⟨sa,hsa,aslot,apath,amode⟩ := hc a ha
  obtain ⟨sb,hsb,bslot,bpath,bmode⟩ := hc b hb
  have overlap := overlap_mono₂ ov apath bpath
  have clash := Mode.clash_mono cl bmode
  rw [Mode.clash_comm] at clash
  have coarse := Mode.clash_mono clash amode
  have valid' : validSlot pg sa.slot := aslot ▸ valid
  exact ⟨_,_,_,_,_,(tmp_hit pg sa sb).mpr ⟨by simpa [aslot,bslot] using ne,
    by simpa [location,aslot,bslot] using overlap,by rwa [Mode.clash_comm]⟩,
    by simp [Ev.isUseOf],tail_ca (mem_createEvs.mpr ⟨sa,hsa,valid',rfl⟩)
      (mem_map_of_mem hsb) (touchTmps_mem valid')⟩

theorem summary_sound (pg : Prog) (sum : List Acc) (hc : Covers pg.body sum) :
    Viol (wrap pg (runtimeMid pg pg.effects)) → Viol (summaryTrace pg sum) := by
  let mid := runtimeMid pg pg.effects
  have extend {e : Ev} (h : e ∈ mid) : e ∈ sumMid pg pg.effects := mem_append_left _ h
  apply caller_transfer pg mid _ (touchViews pg)
  · intro v p m e hm hit
    obtain ⟨a,ha,hit⟩ := sumMid_hit (extend hm) hit
    obtain ⟨b,hb,slot,path,mode⟩ := hc a ha
    exact ⟨_,mem_append_left _ (mem_append_right _ (mem_map_of_mem hb)),
      caller_hit true slot path mode hit⟩
  · intro v u hm use
    exact ⟨_,mem_append_left _ (mem_touchViews.mpr ⟨_,sumMid_use_view (extend hm) use,rfl⟩),
      by simp [Ev.isUseOf]⟩
  · intro t p m e create hm hit
    obtain ⟨a,ha,valid,eq⟩ := sumMid_create (extend create)
    obtain ⟨rfl,rfl,rfl⟩ := Ev.create.inj eq
    obtain ⟨b,hb,hit⟩ := sumMid_hit (extend hm) hit
    obtain ⟨ne,ov,cl⟩ := (tmp_hit pg a b).mp hit
    exact covered_conflict hc ha hb valid ne ov cl
  · intro t p m u hc' hu
    obtain ⟨_,_,_,eq⟩ := sumMid_create (extend hc')
    rw [(Ev.create.inj eq).1]
    exact Q_tmp_use hu

theorem liveOut_use {pg : Prog} {v} (h : viewArgsLiveOut pg = true) (hv : Arg.view v ∈ pg.args) :
    ∃ u ∈ continuation pg (resultPlaces pg), u.isUseOf (.user (.caller v)) = true := by
  obtain ⟨u,hu,use⟩ := any_eq_true.mp (all_eq_true.mp h _ hv)
  exact ⟨u,mem_append_right _ hu,use⟩

theorem inline_no_looser (pg : Prog) (sum : List Acc) (hx : Exact pg.body sum)
    (hlive : viewArgsLiveOut pg = true) (hdisj : slotsDisjoint pg = true) :
    Viol (summaryTrace pg sum) → Viol (inlineTrace pg) := by
  have transfer := caller_transfer pg (sumMid pg sum) (pg.effects.flatMap (inlineEvs pg)) []
  simp only [append_nil,nil_append] at transfer
  apply transfer
  · intro v p m e hm hit
    obtain ⟨a,ha,hit⟩ := sumMid_hit hm hit
    exact ⟨_,mem_inline.mpr ⟨a,hx a ha,Or.inl rfl⟩,
      caller_hit false rfl (prefix_refl _) (Mode.le_refl _) hit⟩
  · intro v u hm use; exact liveOut_use hlive (sumMid_use_view hm use)
  · intro t p m e create heM he
    obtain ⟨s,hs,_,eq⟩ := sumMid_create create
    obtain ⟨rfl,rfl,rfl⟩ := Ev.create.inj eq
    obtain ⟨s',hs',hit⟩ := sumMid_hit heM he
    obtain ⟨hne,hov,hcl⟩ := (tmp_hit pg s s').mp hit
    have := (all_eq_true.1 ((all_eq_true.1 hdisj) s (hx s hs))) s' (hx s' hs')
    simp [hov,hcl,Ne.symm hne] at this
  · intro t p m u hc' hu
    obtain ⟨s, _, _, h'⟩ := sumMid_create hc'
    simp only [createOf, Ev.create.injEq] at h'
    rw [h'.1]; exact Q_tmp_use hu

/-! ## The verdicts -/

private theorem guard_mono {xs ys : List Ev} (h : Viol xs → Viol ys) :
    (!violates ys) = true → (!violates xs) = true := by
  simpa only [Bool.not_eq_true', ← Bool.not_eq_true, violates_iff] using mt h

theorem call_sound (pg : Prog) (sum : List Acc) (hc : Covers pg.body sum)
    (pick : List ResultPlace) (choice : OriginChoice pg pick) :
    Viol (runtimeTrace pg pick) → Viol (summaryTrace pg sum) := by
  let chosen := pick.map ([·])
  let possible := resultPlaces pg
  have len : pick.length = possible.length := by simpa [possible, resultPlaces, summarizeRet] using choice.1
  have component (i : Nat) : chosen[i]?.getD [] <+ possible[i]?.getD [] := by
    by_cases h : i < pick.length
    · simpa [chosen, getElem?_eq_getElem h] using singleton_sublist.mpr (choice.2 i h)
    · simp [chosen, getElem?_eq_none (by omega : pick.length ≤ i)]
  have loans : resultLoans chosen <+ resultLoans possible := by
    apply flatten_sublist_iff.mpr
    refine ⟨_, rfl, fun i hi => ?_⟩
    have h : i < pick.length := by simpa [chosen] using hi
    have hp : i < possible.length := len ▸ h
    have member : pick[i] ∈ possible[i]?.getD [] := choice.2 i h
    simpa [chosen, viewLoans, getElem?_eq_getElem hp] using member
  have post : pg.post.flatMap (stmtEvs pg chosen) <+ pg.post.flatMap (stmtEvs pg possible) := by
    apply flatten_sublist_iff.mpr
    refine ⟨pg.post.map (stmtEvs pg possible), rfl, fun i hi => ?_⟩
    have h : i < pg.post.length := by simpa using hi
    simp only [getElem_map, getElem?_map, getElem?_eq_getElem h, Option.map_some, Option.getD_some]
    cases pg.post[i] <;> try exact Sublist.refl _
    case use v path => cases v <;> first | exact Sublist.refl _ | exact (component _).map _
  have sub : runtimeTrace pg pick <+ wrap pg (runtimeMid pg pg.effects) :=
    (Sublist.refl _).append (loans.append post)
  rintro ⟨t,p,m,e,u,hit,use,trace⟩
  exact summary_sound pg sum hc ⟨t,p,m,e,u,hit,use,trace.trans sub⟩

theorem callOk_runtimeOk (pg : Prog) (pick : List ResultPlace) (steps : List ArgStep := [])
    (choice : OriginChoice (evaluated pg steps) pick) :
    callOk pg steps = true → runtimeOk pg pick steps = true := by
  intro accepted
  obtain ⟨moved,_,ok⟩ := (Option.any_eq_true _ _).mp (Bool.and_eq_true_iff.mp accepted).2
  let atCall := {evaluated pg steps with moved}
  have checked : checkedCall atCall = true := ok
  exact guard_mono (call_sound atCall _ (summarize_covers atCall.body) pick choice)
    (Bool.and_eq_true_iff.mp checked).2

/-- Includes linear refills and stores to ancestors of the moved field. -/
theorem refilled_moveAsRead_sound (pg : Prog) (body : bodyOk pg = true)
    (pick : List ResultPlace) (choice : OriginChoice pg pick) :
    callWithEffect pg moveAsRead = true → runtimeOk pg pick = true := by
  exact guard_mono (call_sound pg _ (refilled_moveAsRead_covers (Bool.and_eq_true_iff.mp body).2) pick choice)

/-! ## Concrete uninitialized storage and view-relative holes -/

private theorem sameSlot_alias {resolve : Nat → Path} {origins : Nat → List Path} {a h : Hole}
    (hs : a.1 = h.1) (hit : overlap (address resolve a) (address resolve h) = true) :
    mayAlias origins a h = true := by
  simpa [mayAlias, hs, address, overlap, List.isPrefixOf_iff_prefix] using hit

private theorem fills_address {resolve : Nat → Path} {a h : Hole} (hf : fills a h = true) :
    (address resolve a).isPrefixOf (address resolve h) = true := by
  obtain ⟨hs,hp⟩ := Bool.and_eq_true_iff.mp hf
  simp only [beq_iff_eq] at hs
  simpa [address, hs, List.isPrefixOf_iff_prefix] using hp

/-- Simulation invariant: each concrete empty place was empty on entry or is
    represented by a live symbolic hole. The latter can only come from a move.
    The alias premise is supplied by possible origins or by the call loans. -/
private theorem exec_refills (checkStore : Bool) {resolve : Nat → Path} {origins : Nat → List Path}
    {normal : Bool} {old : List Path} {taken : Hole → Prop}
    (body : List BodyAcc) (hs : Holes) (dead : List Path)
    (ok : checkRefills origins normal true hs body = true)
    (entry : ∀ a ∈ body, clearAt old (address resolve a.key) = true)
    (moves : ∀ a ∈ body, a.mode = .move → taken a.key)
    (aliases : ∀ a ∈ body, ∀ h, taken h → overlap (address resolve a.key) (address resolve h) →
      mayAlias origins a.key h = true)
    (known : ∀ h ∈ hs.may, taken h)
    (tracked : ∀ p ∈ dead, p ∈ old ∨ ∃ h ∈ hs.may, p = address resolve h) :
    ∃ out, walkStorage checkStore resolve dead body = some out ∧ (normal = true → out ⊆ old) := by
  induction body generalizing hs dead with
  | nil =>
    have empty : hs.may = [] := by simpa [checkRefills] using ok
    exact ⟨dead,rfl,fun _ p hp => by simpa [empty] using tracked p hp⟩
  | cons a rest ih =>
    simp only [checkRefills,Bool.and_eq_true,List.all_eq_true,Bool.not_true,Bool.false_or] at ok
    have wasClear := entry a (mem_cons_self ..)
    simp only [clearAt,Bool.not_eq_true',any_eq_false] at wasClear
    have hit p (hp : p ∈ dead) (over : overlap (address resolve a.key) p) :
        a.mode.store = true ∧ (address resolve a.key).isPrefixOf p = true := by
      rcases tracked p hp with old | ⟨h,hh,rfl⟩
      · exact False.elim (wasClear p old over)
      · obtain ⟨live,check⟩ := ok.1.1 h hh
        have alias := aliases a (mem_cons_self ..) h (known _ hh) over
        simp [live,alias] at check
        exact ⟨check.1,fills_address check.2⟩
    have storeSafe : storeOk dead (address resolve a.key) := by
      simp only [storeOk,Bool.not_eq_true',any_eq_false,Bool.and_eq_true,bne_iff_ne,not_and]
      intro p hp ne sub
      have rev := (hit p hp (by simp [overlap,sub])).2
      exact ne ((isPrefixOf_iff_prefix.mp sub).eq_of_length_le
        (isPrefixOf_iff_prefix.mp rev).length_le)
    have readSafe (h : a.mode.store ≠ true) : clearAt dead (address resolve a.key) := by
      simp only [clearAt,Bool.not_eq_true',any_eq_false]
      exact fun p hp hov => h (hit p hp hov).1
    rw [walkStorage,if_pos (by unfold storageGuard; split <;> simp_all)]
    apply ih _ _ ok.2 (fun b hb => entry b (mem_cons_of_mem _ hb))
      (fun b hb => moves b (mem_cons_of_mem _ hb)) (fun b hb => aliases b (mem_cons_of_mem _ hb))
    · have moved := moves a (mem_cons_self ..)
      intro h hh
      cases hm : a.mode <;> simp_all [Holes.step,BodyOp.update,BodyOp.store] <;> grind
    · intro p hp
      have fill : ∀ h, fills a.key h → (address resolve a.key).isPrefixOf (address resolve h) :=
        fun _ => fills_address
      cases hm : a.mode <;> simp_all only [Holes.step,BodyOp.update,BodyOp.store,beq_self_eq_true,
        reduceCtorEq,beq_iff_eq,if_true,if_false,Bool.false_eq_true,mem_cons,mem_filter,
        Bool.not_eq_true'] <;> grind

/-- A stable concrete choice for each possibly multi-origin view suffices.
    The checker never removes holes from a set of outer owner places. -/
theorem refill_no_uninit {origins : Nat → List Path} {resolve : Nat → Path}
    (choice : ∀ s, resolve s ∈ origins s) {body : List BodyAcc} {normal : Bool}
    (ok : checkRefills origins normal true {} body = true) :
    readsUninit resolve [] body = false := by
  obtain ⟨out,run,_⟩ := exec_refills false (taken := fun _ => True) (old := []) body {} [] ok
    (by simp [clearAt]) (by simp) (fun a _ h _ hit => by
      by_cases same : a.key.1 = h.1
      · exact sameSlot_alias same hit
      · simp only [mayAlias, beq_iff_eq, same, ↓reduceIte, any_eq_true]
        exact ⟨_,choice _,_,choice _,hit⟩) (by simp) (by simp)
  simp [readsUninit, execBody, run]

/-- A foreign slot hitting a moved location would hit the moving slot's
    footprint loan, which is still live at the final temporary touches. -/
private theorem slots_apart_at_move {pg : Prog} {a b : BodyAcc}
    (safe : violates (summaryTrace pg (summarize pg.body)) = false)
    (ha : a ∈ pg.body) (hb : b ∈ pg.body) (move : b.mode = .move)
    (valid : validSlot pg b.slot = true) (different : b.slot ≠ a.slot)
    (hit : overlap (address (base pg) b.key) (address (base pg) a.key) = true) : False := by
  have clash : b.effect.mode.clash a.effect.mode := by simp [BodyAcc.effect, move, Mode.clash]
  obtain ⟨t,p,m,e,u,he,hu,sub⟩ := covered_conflict (summarize_covers pg.body)
    (mem_map_of_mem hb) (mem_map_of_mem ha) valid (Ne.symm different) hit clash
  have bad : Viol (summaryTrace pg (summarize pg.body)) :=
    ⟨t,p,m,e,u,he,hu,by
      simpa only [summaryTrace, wrap, wrapAt, sumTail, append_assoc] using
        sub.trans (sublist_append_right (pg.pre.flatMap (stmtEvs pg [])) _)⟩
  exact Bool.noConfusion (safe.symm.trans (violates_iff.mpr bad))

private theorem absent_mono {xs ys : List α} {f : α → Bool} (sub : xs ⊆ ys)
    (h : (!ys.any f) = true) : (!xs.any f) = true := by
  simp only [Bool.not_eq_true', any_eq_false] at h ⊢
  exact fun p hp => h p (sub hp)

/-- Every concrete set is contained in its may-set. Stores and moves preserve
    containment, and every guard valid for the may-set holds for the subset. -/
private theorem walk_mono (body : List BodyAcc) (resolve : Nat → Path) (strict : Bool)
    {may dead after : List Path} (ok : walkStorage true resolve may body = some after)
    (sub : dead ⊆ may) :
    ∃ out, walkStorage strict resolve dead body = some out ∧ out ⊆ after := by
  induction body generalizing may dead with
  | nil => exact ⟨dead,rfl,(Option.some.inj ok) ▸ sub⟩
  | cons a rest ih =>
    rw [walkStorage] at ok ⊢
    split at ok <;> try contradiction
    rename_i passed
    have guard : storageGuard strict a.mode dead (address resolve a.key) := by
      unfold storageGuard at passed ⊢
      split at passed <;> simp_all
      · exact Or.inr (absent_mono sub passed)
      · exact absent_mono sub passed
    rw [if_pos guard]
    apply ih ok
    cases hm : a.mode <;> simp [BodyOp.update, BodyOp.store, sub] <;> grind

private theorem checkedBody_safe (pg : Prog) (strict : Bool) {dead : List Path}
    (hd : dead ⊆ pg.moved)
    (ok : checkedCall pg = true) :
    ∃ out, walkStorage strict (base pg) dead pg.body = some out ∧ out ⊆ pg.moved := by
  simp only [checkedCall, Bool.and_eq_true, Bool.not_eq_true'] at ok
  obtain ⟨⟨⟨body,entry⟩,_⟩,trace⟩ := ok
  obtain ⟨valid,refills⟩ := Bool.and_eq_true_iff.mp body.2
  have slots := all_eq_true.1 (Bool.and_eq_true_iff.mp valid).2
  let taken := fun (h : Hole) => ∃ b ∈ pg.body, b.mode = .move ∧ h = b.key
  obtain ⟨out,run,tracked⟩ := exec_refills strict (taken := taken) pg.body {} dead refills
    ((entryOk_iff pg).1 entry) (fun b hb hm => ⟨b,hb,hm,rfl⟩) (fun a ha h ⟨b,hb,hm,he⟩ hit => by
      subst h
      by_cases same : a.slot = b.slot
      · exact sameSlot_alias same hit
      · rw [overlap_comm] at hit
        exact False.elim (slots_apart_at_move trace ha hb hm (slots _ hb)
          (Ne.symm same) hit))
    (by simp) (fun _ hp => Or.inl (hd hp))
  exact ⟨out,run,tracked rfl⟩

private theorem region_safe (strict : Bool) (pg : Prog) {dead : List Path} (hd : dead ⊆ pg.moved)
    (ok : checkedCall pg = true) : (region strict pg dead).isSome = true := by
  obtain ⟨out,run,sub⟩ := checkedBody_safe pg strict hd ok
  have post := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp ok).1).2
  obtain ⟨xs,hxs⟩ := Option.isSome_iff_exists.mp post
  obtain ⟨final,hf,_⟩ := walk_mono _ _ strict hxs sub
  simp [region, run, hf]

/-- In the argument expressions, extracted block and caller continuation, any
    subset of the possibly moved entry paths may actually be uninitialized. -/
theorem callOk_no_uninit (pg : Prog) (steps : List ArgStep) {dead : List Path}
    (hd : dead ⊆ pg.moved) (ok : callOk pg steps = true) :
    executionReadsUninit pg dead steps = false := by
  obtain ⟨moved,h,checked⟩ := (Option.any_eq_true _ _).mp (Bool.and_eq_true_iff.mp ok).2
  obtain ⟨out,run,tracked⟩ := walk_mono _ _ false h hd
  let atCall := {evaluated pg steps with moved}
  have safe := region_safe false atCall tracked checked
  simpa [executionReadsUninit, readsUninitAt, execBody, run, atCall, region] using safe

private theorem inline_keeps_entry (pg : Prog) (body : List BodyAcc) {old may out : List Path}
    (incoming : old ⊆ may)
    (stores : ∀ a ∈ body, a.mode.store = true → clearAt old (address (base pg) a.key) = true)
    (ok : walkStorage true (base pg) may body = some out) :
    (∀ a ∈ body, clearAt old (address (base pg) a.key) = true) ∧ old ⊆ out := by
  induction body generalizing may with
  | nil => exact ⟨by simp, (Option.some.inj ok) ▸ incoming⟩
  | cons a rest ih =>
    rw [walkStorage] at ok
    split at ok <;> try contradiction
    rename_i passed
    have clean : clearAt old (address (base pg) a.key) := by
      unfold storageGuard at passed
      split at passed
      · exact stores a (mem_cons_self ..) (by assumption)
      · exact absent_mono incoming passed
    have next : old ⊆ a.mode.update (address (base pg) a.key)
        (address (base pg) a.key).isPrefixOf may := by
      simp only [clearAt,Bool.not_eq_true',any_eq_false,overlap,Bool.or_eq_true,not_or] at clean
      cases hm : a.mode <;> simp_all [BodyOp.update, BodyOp.store] <;> grind
    obtain ⟨hr,ho⟩ := ih next (fun b hb => stores b (mem_cons_of_mem _ hb)) ok
    exact ⟨by simpa using And.intro clean hr, ho⟩

theorem callOk_inlineOk (pg : Prog) (ok : callOk pg = true) : inlineOk pg = true := by
  have checked : checkedCall pg = true := ok
  have safe := region_safe true pg (List.Subset.refl _) checked
  obtain ⟨⟨⟨hb,_⟩,_⟩,ht⟩ := (by simpa only [checkedCall, Bool.and_eq_true] using checked)
  simp [inlineOk, hb, safe, guard_mono (call_no_looser pg _ (summarize_covers pg.body)) ht]

theorem verdict_eq (pg : Prog) (hlive : viewArgsLiveOut pg = true) (hdisj : slotsDisjoint pg = true)
    (hmoved : noStoreMoved pg = true) : callOk pg = inlineOk pg := by
  apply Bool.eq_iff_iff.2 ⟨callOk_inlineOk pg, ?_⟩
  change inlineOk pg = true → checkedCall pg = true
  simp only [checkedCall, inlineOk, Bool.and_eq_true]
  rintro ⟨⟨hb,hi⟩,ht⟩
  simp only [region, Option.isSome_bind, Option.any_eq_true] at hi
  obtain ⟨out,h,post⟩ := hi
  have hs := List.all_eq_true.1 hmoved
  obtain ⟨entry,sub⟩ := inline_keeps_entry pg pg.body (List.Subset.refl _) (fun a ha store => by
    simpa [store, address, BodyAcc.key] using hs a ha) h
  obtain ⟨xs,hxs⟩ := Option.isSome_iff_exists.mp post
  obtain ⟨final,hf,_⟩ := walk_mono _ _ true hxs sub
  exact ⟨⟨⟨hb,(entryOk_iff pg).2 entry⟩,Option.isSome_iff_exists.mpr ⟨final,hf⟩⟩,
    guard_mono (inline_no_looser pg _ (summarize_exact pg.body) hlive hdisj) ht⟩

/-- Compare extraction in the storage state left by argument evaluation. -/
theorem verdict_eq_noReserve (pg : Prog) (steps : List ArgStep) {moved : List Path}
    (wf : mutArgsWf pg steps = true)
    (state : checkStorage pg [] pg.moved (argStorage steps) = some moved)
    (live : viewArgsLiveOut (evaluated pg steps) = true)
    (disjoint : slotsDisjoint (evaluated pg steps) = true)
    (stores : noStoreMoved {evaluated pg steps with moved} = true) :
    callOk pg steps = inlineOk {evaluated pg steps with moved} := by
  have eq := verdict_eq {evaluated pg steps with moved} live disjoint stores
  simpa [callOk, stagedVerdict, wf, state] using
    (show checkedCall {evaluated pg steps with moved} = _ from eq)

theorem inlineOk_no_uninit (pg : Prog) {dead : List Path} (hd : dead ⊆ pg.moved)
    (ok : inlineOk pg = true) : executionReadsUninit pg dead = false := by
  have init := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp ok).1).2
  simp only [region, Option.isSome_bind, Option.any_eq_true] at init
  obtain ⟨xs,h,post⟩ := init
  obtain ⟨out,run,sub⟩ := walk_mono _ _ false h hd
  obtain ⟨ys,hys⟩ := Option.isSome_iff_exists.mp post
  obtain ⟨final,hf,_⟩ := walk_mono _ _ false hys sub
  change ((walkStorage false (base pg) dead pg.body).bind _).isNone = false
  simp [evaluated, run, hf]

end Mutual
