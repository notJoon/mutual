import Mutual.Viol
import Mutual.Summary

/-!
# Main theorems

* `call_sound`: if the call checker accepts, the call runs without a loan violation.
* `call_no_looser`: the call checker never accepts code the inline checker rejects.
* `inline_no_looser`: under `viewArgsLiveOut` and `slotsDisjoint`, the converse holds.
* `verdict_eq`: so under those conditions extraction keeps the verdict.

The first three hold for any summary that `Covers` (respectively is `Exact` for) the body.
-/

namespace Mutual
open List

/-! ## Event keys -/

def Ev.key : Ev → Option (Option Tag × Path × Mode)
  | .create t q m => some (some t, q, m)
  | .acc via q m => some (via, q, m)
  | .touch _ => none

theorem Ev.hits_iff {e : Ev} {t p m} :
    e.hits t p m = true ↔
      ∃ a q m', e.key = some (a, q, m') ∧ a ≠ some t ∧ overlap p q = true ∧ m.clash m' = true := by
  cases e <;> simp [Ev.hits, Ev.key, bne_iff_ne, ne_eq, and_assoc]

theorem Mode.clash_comm (a b : Mode) : a.clash b = b.clash a := by
  cases a <;> cases b <;> rfl

theorem Mode.clash_mono {m a b : Mode} (h : m.clash a = true) (hle : a.le b = true) :
    m.clash b = true := by
  cases m <;> cases a <;> cases b <;> simp_all [Mode.clash, Mode.le]

theorem overlap_comm (p q : Path) : overlap p q = overlap q p := by
  simp [overlap, Bool.or_comm]

theorem overlap_mono {p b x r : Path} (h : overlap p (b ++ x) = true) (hr : r <+: x) :
    overlap p (b ++ r) = true := by
  simp only [overlap, Bool.or_eq_true, isPrefixOf_iff_prefix] at h ⊢
  have hbr : b ++ r <+: b ++ x := (prefix_append_right_inj b).2 hr
  rcases h with h | h
  · rcases Nat.le_total p.length (b ++ r).length with hl | hl
    · exact Or.inl (prefix_of_prefix_length_le h hbr hl)
    · exact Or.inr (prefix_of_prefix_length_le hbr h hl)
  · exact Or.inr (hbr.trans h)

theorem overlap_mono₂ {b₁ x₁ r₁ b₂ x₂ r₂ : Path} (h : overlap (b₁ ++ x₁) (b₂ ++ x₂) = true)
    (h₁ : r₁ <+: x₁) (h₂ : r₂ <+: x₂) : overlap (b₁ ++ r₁) (b₂ ++ r₂) = true := by
  have := overlap_mono h h₂
  rw [overlap_comm] at this ⊢
  exact overlap_mono this h₁

/-- A coarser event (same or comparable actor, ancestor place, stronger mode) hits whatever the original hits. -/
theorem hits_coarse {e e' : Ev} {t p m a a' b x r} {m₁ m₂ : Mode}
    (he : e.key = some (a, b ++ x, m₁)) (he' : e'.key = some (a', b ++ r, m₂))
    (ha : a ≠ some t → a' ≠ some t) (hr : r <+: x) (hm : m₁.le m₂ = true) :
    e.hits t p m = true → e'.hits t p m = true := by
  intro h
  obtain ⟨a₀, q₀, m₀, hk, hne, hov, hcl⟩ := Ev.hits_iff.1 h
  rw [he] at hk
  simp only [Option.some.injEq, Prod.mk.injEq] at hk
  obtain ⟨rfl, rfl, rfl⟩ := hk
  exact Ev.hits_iff.2 ⟨a', b ++ r, m₂, he', ha hne, overlap_mono hov hr, Mode.clash_mono hcl hm⟩

/-! ## Targets -/

def base (pg : Prog) (s : Nat) : Path :=
  match pg.args[s]? with
  | some (.place q) => q
  | some (.view v) => (originOf pg v).1
  | none => []

def viaOf (pg : Prog) (viaTmp : Bool) (s : Nat) : Option Tag :=
  match pg.args[s]? with
  | some (.place _) => if viaTmp then some (.tmp s) else none
  | some (.view v) => some (.user v)
  | none => none

theorem target_eq (pg : Prog) (b : Bool) (a : Acc) :
    target pg b a = (viaOf pg b a.slot, base pg a.slot ++ a.path) := by
  unfold target viaOf base
  split <;> simp_all

theorem accEv_key (pg : Prog) (b : Bool) (a : Acc) :
    (accEv pg b a).key = some (viaOf pg b a.slot, base pg a.slot ++ a.path, a.mode) := by
  simp [accEv, target_eq, Ev.key]

theorem viaOf_user {pg : Prog} {b s v} : viaOf pg b s = some (.user v) ↔ pg.args[s]? = some (.view v) := by
  unfold viaOf
  split <;> simp_all <;> split <;> simp

theorem viaOf_user_ne {pg : Prog} {b b' s v} (h : viaOf pg b s ≠ some (.user v)) :
    viaOf pg b' s ≠ some (.user v) := by
  rwa [Ne, viaOf_user, ← viaOf_user (b := b)]

theorem viaOf_true_tmp {pg : Prog} {s s'} (h : isPlaceSlot pg s = true) :
    viaOf pg true s = some (.tmp s') ↔ s' = s := by
  unfold isPlaceSlot at h
  unfold viaOf
  split <;> simp_all [eq_comm]

theorem viaOf_true_not_tmp {pg : Prog} {s s'} (h : isPlaceSlot pg s = false) :
    viaOf pg true s ≠ some (.tmp s') := by
  unfold isPlaceSlot at h
  unfold viaOf
  split <;> simp_all

theorem isUseOf_user_accEv {pg : Prog} {b a v} (h : (accEv pg b a).isUseOf (.user v) = true) :
    Arg.view v ∈ pg.args := by
  simp only [accEv, target_eq] at h
  cases hv : viaOf pg b a.slot with
  | none => simp [hv, Ev.isUseOf] at h
  | some t' =>
    simp only [hv, Ev.isUseOf, beq_iff_eq] at h
    subst h
    exact mem_of_getElem? (viaOf_user.1 hv)

theorem touchViews_mem {pg : Prog} {v} (h : Arg.view v ∈ pg.args) : Ev.touch (.user v) ∈ touchViews pg := by
  unfold touchViews
  exact mem_filterMap.2 ⟨_, h, rfl⟩

theorem mem_touchViews {pg : Prog} {e} (h : e ∈ touchViews pg) : ∃ v, Arg.view v ∈ pg.args ∧ e = .touch (.user v) := by
  unfold touchViews at h
  obtain ⟨x, hx, hxe⟩ := mem_filterMap.1 h
  cases x with
  | view v => exact ⟨v, hx, by simp at hxe; exact hxe.symm⟩
  | place => simp at hxe

theorem touchTmps_mem {pg : Prog} {s} (h : isPlaceSlot pg s = true) : Ev.touch (.tmp s) ∈ touchTmps pg := by
  unfold touchTmps
  refine mem_filterMap.2 ⟨s, mem_range.2 ?_, by simp [h]⟩
  unfold isPlaceSlot at h
  split at h
  · rename_i heq; exact (List.getElem?_eq_some_iff.1 heq).1
  · simp at h

theorem mem_touchTmps {pg : Prog} {e} (h : e ∈ touchTmps pg) : ∃ s, e = .touch (.tmp s) := by
  unfold touchTmps at h
  obtain ⟨s, _, hse⟩ := mem_filterMap.1 h
  split at hse <;> simp_all
  exact ⟨s, hse.symm⟩

def createOf (pg : Prog) (a : Acc) : Ev := .create (.tmp a.slot) (base pg a.slot ++ a.path) a.mode

theorem mem_createEvs {pg : Prog} {l e} :
    e ∈ createEvs pg l ↔ ∃ a ∈ l, isPlaceSlot pg a.slot = true ∧ e = createOf pg a := by
  simp only [createEvs, mem_map, mem_filter, target_eq, createOf]
  constructor
  · rintro ⟨a, ⟨ha, hp⟩, rfl⟩; exact ⟨a, ha, hp, rfl⟩
  · rintro ⟨a, ha, hp, rfl⟩; exact ⟨a, ⟨ha, hp⟩, rfl⟩

theorem createOf_key (pg : Prog) (a : Acc) :
    (createOf pg a).key = some (some (.tmp a.slot), base pg a.slot ++ a.path, a.mode) := rfl

/-! ## Caller events carry no temporaries -/

theorem stmtEv_create {pg : Prog} {st t p m} (h : stmtEv pg st = .create t p m) : ∃ v, t = .user v := by
  cases st <;> simp [stmtEv] at h
  exact ⟨_, h.1.symm⟩

theorem stmtEv_tmp_use (pg : Prog) (st : Stmt) (s : Nat) : (stmtEv pg st).isUseOf (.tmp s) = false := by
  cases st <;> simp [stmtEv, Ev.isUseOf]

theorem P_create {pg : Prog} {t p m} (h : Ev.create t p m ∈ pg.pre.map (stmtEv pg)) : ∃ v, t = .user v := by
  obtain ⟨st, _, hst⟩ := mem_map.1 h
  exact stmtEv_create hst

theorem Q_tmp_use {pg : Prog} {u s} (h : u ∈ pg.post.map (stmtEv pg)) : u.isUseOf (.tmp s) = false := by
  obtain ⟨st, _, rfl⟩ := mem_map.1 h
  exact stmtEv_tmp_use pg st s

theorem accEv_ne_create (pg : Prog) (b : Bool) (a : Acc) (t p m) : accEv pg b a ≠ .create t p m := by
  simp [accEv]

/-! ## Uses of caller views inside the call -/

/-- In the summary trace every view argument is touched at the end of the call. -/
theorem summary_mid_split (pg : Prog) (sum : List Acc) {x y : Ev}
    (hx : x ∈ createEvs pg sum ++ sum.map (accEv pg true)) (hy : y ∈ touchViews pg ++ pg.post.map (stmtEv pg)) :
    [x, y] <+ createEvs pg sum ++ sum.map (accEv pg true) ++ touchTmps pg ++ touchViews pg ++
      pg.post.map (stmtEv pg) := by
  have := pair_sublist_of_mem hx (mem_append_right (touchTmps pg) hy)
  simpa only [append_assoc] using this

/-! ## Theorem 1: the call checker never accepts what the inline checker rejects -/

theorem call_no_looser (pg : Prog) (sum : List Acc) (hc : Covers pg.body sum) :
    Viol (inlineTrace pg) → Viol (summaryTrace pg sum) := by
  unfold inlineTrace summaryTrace wrap
  apply viol_transfer
  · intro t p m e u hcP he hu hpos
    obtain ⟨v₀, rfl⟩ := P_create hcP
    have heM : e ∈ pg.body.map (accEv pg false) := by
      rcases hpos with h | h
      · exact h.subset (by simp)
      · exact h.1
    obtain ⟨a, ha, rfl⟩ := mem_map.1 heM
    obtain ⟨s, hs, hslot, hpre, hm⟩ := hc a ha
    have he' : (accEv pg true s).hits (.user v₀) p m = true :=
      hits_coarse (accEv_key pg false a) (by rw [accEv_key, hslot]) (viaOf_user_ne (b' := true)) hpre hm he
    have hy : ∃ u' ∈ touchViews pg ++ pg.post.map (stmtEv pg), u'.isUseOf (.user v₀) = true := by
      rcases hpos with h | ⟨_, huQ⟩
      · have huM : u ∈ pg.body.map (accEv pg false) := h.subset (by simp)
        obtain ⟨b, _, rfl⟩ := mem_map.1 huM
        exact ⟨_, mem_append_left _ (touchViews_mem (isUseOf_user_accEv hu)), by simp [Ev.isUseOf]⟩
      · exact ⟨u, mem_append_right _ huQ, hu⟩
    obtain ⟨u', hu'm, hu'⟩ := hy
    exact ⟨_, u', he', hu', summary_mid_split pg sum (mem_append_right _ (mem_map_of_mem hs)) hu'm⟩
  · intro t p m u hcP hu huse
    obtain ⟨v₀, rfl⟩ := P_create hcP
    obtain ⟨b, _, rfl⟩ := mem_map.1 hu
    exact ⟨_, mem_append_left _ (mem_append_right _ (touchViews_mem (isUseOf_user_accEv huse))),
      by simp [Ev.isUseOf]⟩
  · intro t p m e u _ _ h
    have : Ev.create t p m ∈ pg.body.map (accEv pg false) := h.subset (by simp)
    obtain ⟨a, _, ha⟩ := mem_map.1 this
    exact absurd ha (accEv_ne_create _ _ _ _ _ _)
  · intro t p m u h
    obtain ⟨a, _, ha⟩ := mem_map.1 h
    exact absurd ha (accEv_ne_create _ _ _ _ _ _)

/-! ## Theorem 2: soundness of the call checker against the runtime -/

theorem two_mem_order {x y : α} {l : List α} (hx : x ∈ l) (hy : y ∈ l) (hne : x ≠ y) :
    [x, y] <+ l ∨ [y, x] <+ l := by
  induction l with
  | nil => simp at hx
  | cons z rest ih =>
    rcases mem_cons.1 hx with rfl | hx'
    · rcases mem_cons.1 hy with rfl | hy'
      · exact absurd rfl hne
      · exact Or.inl (cons_sublist_cons.2 (singleton_sublist.2 hy'))
    · rcases mem_cons.1 hy with rfl | hy'
      · exact Or.inr (cons_sublist_cons.2 (singleton_sublist.2 hx'))
      · rcases ih hx' hy' with h | h
        · exact Or.inl (h.cons _)
        · exact Or.inr (h.cons _)

/-- Middle of the summary trace followed by the caller suffix. -/
abbrev sumTail (pg : Prog) (sum : List Acc) : List Ev :=
  createEvs pg sum ++ sum.map (accEv pg true) ++ touchTmps pg ++ touchViews pg ++
    pg.post.map (stmtEv pg)

theorem tail_cc {pg : Prog} {sum : List Acc} {x y z : Ev} (hxy : [x, y] <+ createEvs pg sum)
    (hz : z ∈ touchTmps pg) : [x, y, z] <+ sumTail pg sum := by
  have hz' : z ∈ touchTmps pg ++ (touchViews pg ++ pg.post.map (stmtEv pg)) := mem_append_left _ hz
  have := (hxy.trans (sublist_append_left _ (sum.map (accEv pg true)))).append (singleton_sublist.2 hz')
  simpa only [sumTail, append_assoc, cons_append, nil_append] using this

theorem tail_ca {pg : Prog} {sum : List Acc} {x y z : Ev} (hx : x ∈ createEvs pg sum)
    (hy : y ∈ sum.map (accEv pg true)) (hz : z ∈ touchTmps pg) : [x, y, z] <+ sumTail pg sum := by
  have hz' : z ∈ touchTmps pg ++ (touchViews pg ++ pg.post.map (stmtEv pg)) := mem_append_left _ hz
  have := (pair_sublist_of_mem hx hy).append (singleton_sublist.2 hz')
  simpa only [sumTail, append_assoc, cons_append, nil_append] using this

theorem createOf_hits {pg : Prog} {a b : Acc}
    (hs : a.slot ≠ b.slot) (hov : overlap (base pg a.slot ++ a.path) (base pg b.slot ++ b.path) = true)
    (hcl : a.mode.clash b.mode = true) :
    (createOf pg b).hits (.tmp a.slot) (base pg a.slot ++ a.path) a.mode = true :=
  Ev.hits_iff.2 ⟨_, _, _, createOf_key pg b, by simpa [eq_comm] using hs, hov, hcl⟩

/-- Coarsen both sides of a conflict between two body accesses. -/
theorem conflict_coarse {pg : Prog} {a b sa sb : Acc}
    (hsa : sa.slot = a.slot) (hpa : sa.path <+: a.path) (hma : a.mode.le sa.mode = true)
    (hsb : sb.slot = b.slot) (hpb : sb.path <+: b.path) (hmb : b.mode.le sb.mode = true)
    (hov : overlap (base pg a.slot ++ a.path) (base pg b.slot ++ b.path) = true)
    (hcl : a.mode.clash b.mode = true) :
    overlap (base pg sa.slot ++ sa.path) (base pg sb.slot ++ sb.path) = true ∧
      sa.mode.clash sb.mode = true := by
  rw [hsa, hsb]
  refine ⟨overlap_mono₂ hov hpa hpb, ?_⟩
  have h1 := Mode.clash_mono hcl hmb
  rw [Mode.clash_comm] at h1 ⊢
  exact Mode.clash_mono h1 hma

theorem call_sound (pg : Prog) (sum : List Acc) (hc : Covers pg.body sum) :
    Viol (runtimeTrace pg) → Viol (summaryTrace pg sum) := by
  unfold runtimeTrace summaryTrace wrap
  apply viol_transfer
  · -- a caller loan hit inside the call
    intro t p m e u hcP he hu hpos
    obtain ⟨v₀, rfl⟩ := P_create hcP
    have heM : e ∈ createEvs pg pg.body ++ pg.body.map (accEv pg true) ++ touchTmps pg := by
      rcases hpos with h | h
      · exact h.subset (by simp)
      · exact h.1
    have hy : ∃ u' ∈ touchViews pg ++ pg.post.map (stmtEv pg), u'.isUseOf (.user v₀) = true := by
      rcases hpos with h | ⟨_, huQ⟩
      · have huM : u ∈ createEvs pg pg.body ++ pg.body.map (accEv pg true) ++ touchTmps pg :=
          h.subset (by simp)
        rcases mem_append.1 huM with h' | h'
        · rcases mem_append.1 h' with h'' | h''
          · obtain ⟨_, _, _, rfl⟩ := mem_createEvs.1 h''; simp [createOf, Ev.isUseOf] at hu
          · obtain ⟨b, _, rfl⟩ := mem_map.1 h''
            exact ⟨_, mem_append_left _ (touchViews_mem (isUseOf_user_accEv hu)), by simp [Ev.isUseOf]⟩
        · obtain ⟨_, rfl⟩ := mem_touchTmps h'; simp [Ev.isUseOf] at hu
      · exact ⟨u, mem_append_right _ huQ, hu⟩
    obtain ⟨u', hu'm, hu'⟩ := hy
    rcases mem_append.1 heM with h | h
    · rcases mem_append.1 h with h' | h'
      · obtain ⟨a, ha, hpa, rfl⟩ := mem_createEvs.1 h'
        obtain ⟨s, hs, hslot, hpre, hm⟩ := hc a ha
        have hhit : (createOf pg s).hits (.user v₀) p m = true :=
          hits_coarse (createOf_key pg a) (by rw [createOf_key, hslot]) (by simp) hpre hm he
        exact ⟨_, u', hhit, hu', summary_mid_split pg sum
          (mem_append_left _ (mem_createEvs.2 ⟨s, hs, hslot ▸ hpa, rfl⟩)) hu'm⟩
      · obtain ⟨a, ha, rfl⟩ := mem_map.1 h'
        obtain ⟨s, hs, hslot, hpre, hm⟩ := hc a ha
        have hhit : (accEv pg true s).hits (.user v₀) p m = true :=
          hits_coarse (accEv_key pg true a) (by rw [accEv_key, hslot]) id hpre hm he
        exact ⟨_, u', hhit, hu', summary_mid_split pg sum (mem_append_right _ (mem_map_of_mem hs)) hu'm⟩
    · obtain ⟨_, rfl⟩ := mem_touchTmps h; simp [Ev.hits] at he
  · -- a caller view used inside the call
    intro t p m u hcP hu huse
    obtain ⟨v₀, rfl⟩ := P_create hcP
    rcases mem_append.1 hu with h | h
    · rcases mem_append.1 h with h' | h'
      · obtain ⟨_, _, _, rfl⟩ := mem_createEvs.1 h'; simp [createOf, Ev.isUseOf] at huse
      · obtain ⟨b, _, rfl⟩ := mem_map.1 h'
        exact ⟨_, mem_append_left _ (mem_append_right _ (touchViews_mem (isUseOf_user_accEv huse))),
          by simp [Ev.isUseOf]⟩
    · obtain ⟨_, rfl⟩ := mem_touchTmps h; simp [Ev.isUseOf] at huse
  · -- a temporary loan of the call is hit inside the call
    intro t p m e u he _ h
    have hcM : Ev.create t p m ∈ createEvs pg pg.body ++ pg.body.map (accEv pg true) ++ touchTmps pg :=
      h.subset (by simp)
    have hcCr : Ev.create t p m ∈ createEvs pg pg.body := by
      rcases mem_append.1 hcM with h' | h'
      · rcases mem_append.1 h' with h'' | h''
        · exact h''
        · obtain ⟨_, _, h3⟩ := mem_map.1 h''; exact absurd h3 (accEv_ne_create _ _ _ _ _ _)
      · obtain ⟨_, h3⟩ := mem_touchTmps h'; simp at h3
    obtain ⟨a, ha, hpa, hca⟩ := mem_createEvs.1 hcCr
    simp only [createOf, Ev.create.injEq] at hca
    obtain ⟨rfl, rfl, rfl⟩ := hca
    obtain ⟨sa, hsa, hslota, hprea, hma⟩ := hc a ha
    have hpsa : isPlaceSlot pg sa.slot = true := hslota ▸ hpa
    have hcS : createOf pg sa ∈ createEvs pg sum := mem_createEvs.2 ⟨sa, hsa, hpsa, rfl⟩
    have heM : e ∈ createEvs pg pg.body ++ pg.body.map (accEv pg true) ++ touchTmps pg :=
      h.subset (by simp)
    rcases mem_append.1 heM with h' | h'
    · rcases mem_append.1 h' with hcr | hac
      · -- the hit is another temporary's creation
        obtain ⟨b, hb, hpb, rfl⟩ := mem_createEvs.1 hcr
        obtain ⟨_, _, _, hk, hne, hov, hcl⟩ := Ev.hits_iff.1 he
        simp only [createOf_key, Option.some.injEq, Prod.mk.injEq] at hk
        obtain ⟨rfl, rfl, rfl⟩ := hk
        have hab : a.slot ≠ b.slot := fun h => hne (by rw [h])
        obtain ⟨sb, hsb, hslotb, hpreb, hmb⟩ := hc b hb
        have hpsb : isPlaceSlot pg sb.slot = true := hslotb ▸ hpb
        have hcS' : createOf pg sb ∈ createEvs pg sum := mem_createEvs.2 ⟨sb, hsb, hpsb, rfl⟩
        obtain ⟨hov', hcl'⟩ := conflict_coarse hslota hprea hma hslotb hpreb hmb hov hcl
        have hss : sa.slot ≠ sb.slot := by rw [hslota, hslotb]; exact hab
        have hneq : createOf pg sa ≠ createOf pg sb := by
          intro heq; simp only [createOf, Ev.create.injEq, Tag.tmp.injEq] at heq; exact hss heq.1
        rcases two_mem_order hcS hcS' hneq with ho | ho
        · exact ⟨_, _, _, _, _, createOf_hits hss hov' hcl', by simp [Ev.isUseOf],
            tail_cc ho (touchTmps_mem hpsa)⟩
        · rw [overlap_comm] at hov'
          rw [Mode.clash_comm] at hcl'
          exact ⟨_, _, _, _, _, createOf_hits (Ne.symm hss) hov' hcl', by simp [Ev.isUseOf],
            tail_cc ho (touchTmps_mem hpsb)⟩
      · -- the hit is an access of the call
        obtain ⟨b, hb, rfl⟩ := mem_map.1 hac
        obtain ⟨_, _, _, hk, hne, hov, hcl⟩ := Ev.hits_iff.1 he
        simp only [accEv_key, Option.some.injEq, Prod.mk.injEq] at hk
        obtain ⟨rfl, rfl, rfl⟩ := hk
        obtain ⟨sb, hsb, hslotb, hpreb, hmb⟩ := hc b hb
        obtain ⟨hov', hcl'⟩ := conflict_coarse hslota hprea hma hslotb hpreb hmb hov hcl
        have hhit : (accEv pg true sb).hits (.tmp sa.slot) (base pg sa.slot ++ sa.path) sa.mode = true :=
          Ev.hits_iff.2 ⟨_, _, _, accEv_key pg true sb, by rw [hslotb, hslota]; exact hne, hov', hcl'⟩
        exact ⟨_, _, _, _, _, hhit, by simp [Ev.isUseOf],
          tail_ca hcS (mem_map_of_mem hsb) (touchTmps_mem hpsa)⟩
    · obtain ⟨_, rfl⟩ := mem_touchTmps h'; simp [Ev.hits] at he
  · -- temporaries are never used after the call
    intro t p m u hc' hu
    rcases mem_append.1 hc' with h' | h'
    · rcases mem_append.1 h' with h'' | h''
      · obtain ⟨_, _, _, h3⟩ := mem_createEvs.1 h''
        simp only [createOf, Ev.create.injEq] at h3
        rw [h3.1]; exact Q_tmp_use hu
      · obtain ⟨_, _, h3⟩ := mem_map.1 h''; exact absurd h3 (accEv_ne_create _ _ _ _ _ _)
    · obtain ⟨_, h3⟩ := mem_touchTmps h'; simp at h3


/-! ## Theorem 3: under the side conditions the call is no stricter than the inline code -/

theorem liveOut_use {pg : Prog} {v} (h : viewArgsLiveOut pg = true) (hv : Arg.view v ∈ pg.args) :
    ∃ u ∈ pg.post.map (stmtEv pg), u.isUseOf (.user v) = true := by
  have := (all_eq_true.1 h) _ hv
  simp only at this
  obtain ⟨st, hst, hm⟩ := any_eq_true.1 this
  cases st with
  | use w =>
    simp only [mentions, beq_iff_eq] at hm
    subst hm
    exact ⟨_, mem_map_of_mem hst, by simp [stmtEv, Ev.isUseOf]⟩
  | _ => simp [mentions] at hm

abbrev sumMid (pg : Prog) (sum : List Acc) : List Ev :=
  createEvs pg sum ++ sum.map (accEv pg true) ++ touchTmps pg ++ touchViews pg

theorem sumMid_use_view {pg : Prog} {sum : List Acc} {u v} (hu : u ∈ sumMid pg sum)
    (huse : u.isUseOf (.user v) = true) : Arg.view v ∈ pg.args := by
  simp only [sumMid, mem_append] at hu
  rcases hu with ((h | h) | h) | h
  · obtain ⟨_, _, _, rfl⟩ := mem_createEvs.1 h; simp [createOf, Ev.isUseOf] at huse
  · obtain ⟨b, _, rfl⟩ := mem_map.1 h; exact isUseOf_user_accEv huse
  · obtain ⟨_, rfl⟩ := mem_touchTmps h; simp [Ev.isUseOf] at huse
  · obtain ⟨w, hw, rfl⟩ := mem_touchViews h
    simp only [Ev.isUseOf, beq_iff_eq, Tag.user.injEq] at huse
    exact huse ▸ hw

theorem viaOf_place_false {pg : Prog} {s} (h : isPlaceSlot pg s = true) : viaOf pg false s = none := by
  unfold isPlaceSlot at h
  unfold viaOf
  split <;> simp_all

theorem sumMid_hit_cases {pg : Prog} {sum : List Acc} {e t p m} (he : e ∈ sumMid pg sum)
    (hh : e.hits t p m = true) :
    ∃ s ∈ sum, (isPlaceSlot pg s.slot = true ∧ e = createOf pg s) ∨ e = accEv pg true s := by
  simp only [sumMid, mem_append] at he
  rcases he with ((h | h) | h) | h
  · obtain ⟨s, hs, hp, rfl⟩ := mem_createEvs.1 h; exact ⟨s, hs, Or.inl ⟨hp, rfl⟩⟩
  · obtain ⟨s, hs, rfl⟩ := mem_map.1 h; exact ⟨s, hs, Or.inr rfl⟩
  · obtain ⟨_, rfl⟩ := mem_touchTmps h; simp [Ev.hits] at hh
  · obtain ⟨_, _, rfl⟩ := mem_touchViews h; simp [Ev.hits] at hh

theorem sumMid_create {pg : Prog} {sum : List Acc} {t p m} (h : Ev.create t p m ∈ sumMid pg sum) :
    ∃ s ∈ sum, isPlaceSlot pg s.slot = true ∧ Ev.create t p m = createOf pg s := by
  simp only [sumMid, mem_append] at h
  rcases h with ((h | h) | h) | h
  · exact mem_createEvs.1 h
  · obtain ⟨_, _, h'⟩ := mem_map.1 h; exact absurd h' (accEv_ne_create _ _ _ _ _ _)
  · obtain ⟨_, h'⟩ := mem_touchTmps h; simp at h'
  · obtain ⟨_, _, h'⟩ := mem_touchViews h; simp at h'

theorem inline_no_looser (pg : Prog) (sum : List Acc) (hx : Exact pg.body sum)
    (hlive : viewArgsLiveOut pg = true) (hdisj : slotsDisjoint pg = true) :
    Viol (summaryTrace pg sum) → Viol (inlineTrace pg) := by
  unfold summaryTrace inlineTrace wrap
  apply viol_transfer
  · intro t p m e u hcP he hu hpos
    obtain ⟨v₀, rfl⟩ := P_create hcP
    have heM : e ∈ sumMid pg sum := by
      rcases hpos with h | h
      · exact h.subset (by simp)
      · exact h.1
    have hy : ∃ u' ∈ pg.post.map (stmtEv pg), u'.isUseOf (.user v₀) = true := by
      rcases hpos with h | ⟨_, huQ⟩
      · exact liveOut_use hlive (sumMid_use_view (h.subset (by simp)) hu)
      · exact ⟨u, huQ, hu⟩
    obtain ⟨u', hu'm, hu'⟩ := hy
    obtain ⟨s, hs, hcase⟩ := sumMid_hit_cases heM he
    have hhit : (accEv pg false s).hits (.user v₀) p m = true := by
      rcases hcase with ⟨hp, rfl⟩ | rfl
      · exact hits_coarse (createOf_key pg s) (accEv_key pg false s)
          (fun _ => by rw [viaOf_place_false hp]; simp) (prefix_refl _) (Mode.le_refl _) he
      · exact hits_coarse (accEv_key pg true s) (accEv_key pg false s) viaOf_user_ne
          (prefix_refl _) (Mode.le_refl _) he
    exact ⟨_, u', hhit, hu', pair_sublist_of_mem (mem_map_of_mem (hx s hs)) hu'm⟩
  · intro t p m u hcP hu huse
    obtain ⟨v₀, rfl⟩ := P_create hcP
    obtain ⟨u', hu'm, hu'⟩ := liveOut_use hlive (sumMid_use_view hu huse)
    exact ⟨u', mem_append_right _ hu'm, hu'⟩
  · intro t p m e u he _ h
    have hcM : Ev.create t p m ∈ sumMid pg sum := h.subset (by simp)
    obtain ⟨s, hs, hps, hcs⟩ := sumMid_create hcM
    simp only [createOf, Ev.create.injEq] at hcs
    obtain ⟨rfl, rfl, rfl⟩ := hcs
    have heM : e ∈ sumMid pg sum := h.subset (by simp)
    obtain ⟨s', hs', hcase'⟩ := sumMid_hit_cases heM he
    -- both summary entries are body accesses through different slots that conflict
    have hconf : s.slot ≠ s'.slot ∧
        overlap (base pg s.slot ++ s.path) (base pg s'.slot ++ s'.path) = true ∧
        s.mode.clash s'.mode = true := by
      obtain ⟨_, _, _, hk, hne, hov, hcl⟩ := Ev.hits_iff.1 he
      rcases hcase' with ⟨_, rfl⟩ | rfl
      · simp only [createOf_key, Option.some.injEq, Prod.mk.injEq] at hk
        obtain ⟨rfl, rfl, rfl⟩ := hk
        exact ⟨fun h => hne (by rw [h]), hov, hcl⟩
      · simp only [accEv_key, Option.some.injEq, Prod.mk.injEq] at hk
        obtain ⟨rfl, rfl, rfl⟩ := hk
        refine ⟨fun h => hne ?_, hov, hcl⟩
        rw [← h]; exact (viaOf_true_tmp hps).2 rfl
    obtain ⟨hne, hov, hcl⟩ := hconf
    have := (all_eq_true.1 ((all_eq_true.1 hdisj) s (hx s hs))) s' (hx s' hs')
    simp [target_eq, hov, hcl, hne] at this
  · intro t p m u hc' hu
    obtain ⟨s, _, _, h'⟩ := sumMid_create hc'
    simp only [createOf, Ev.create.injEq] at h'
    rw [h'.1]; exact Q_tmp_use hu

/-! ## The verdicts -/

theorem callOk_runtimeOk (pg : Prog) : callOk pg = true → runtimeOk pg = true := by
  unfold callOk runtimeOk
  intro h
  cases hr : violates (runtimeTrace pg)
  · rfl
  · have := violates_iff.2 (call_sound pg _ (summarize_covers pg.body) (violates_iff.1 hr))
    simp [this] at h

theorem callOk_inlineOk (pg : Prog) : callOk pg = true → inlineOk pg = true := by
  unfold callOk inlineOk
  intro h
  cases hr : violates (inlineTrace pg)
  · rfl
  · have := violates_iff.2 (call_no_looser pg _ (summarize_covers pg.body) (violates_iff.1 hr))
    simp [this] at h

/-- Extraction keeps the verdict when view arguments outlive the call and slots do not conflict. -/
theorem verdict_eq (pg : Prog) (hlive : viewArgsLiveOut pg = true) (hdisj : slotsDisjoint pg = true) :
    callOk pg = inlineOk pg := by
  cases hc : callOk pg
  · unfold callOk at hc
    unfold inlineOk
    have hv : violates (summaryTrace pg (summarize pg.body)) = true := by simpa using hc
    have := violates_iff.2 (inline_no_looser pg _ (summarize_exact pg.body) hlive hdisj (violates_iff.1 hv))
    simp [this]
  · exact (callOk_inlineOk pg hc).symm

end Mutual
