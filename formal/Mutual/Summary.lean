import Mutual.Model

/-! The footprint summary covers every body access and invents none. -/

namespace Mutual
open List

/-- Each body access has an ancestor in the summary with sufficient permission. -/
def Covers (body : List BodyAcc) (sum : List Acc) : Prop :=
  ∀ a ∈ body.map BodyAcc.effect, ∃ e ∈ sum, e.slot = a.slot ∧ e.path <+: a.path ∧ a.mode.le e.mode

/-- Every summary entry is the loan effect of an actual body operation. -/
def Exact (body : List BodyAcc) (sum : List Acc) : Prop := ∀ e ∈ sum, e ∈ body.map BodyAcc.effect

theorem Mode.le_refl (m : Mode) : m.le m = true := by cases m <;> rfl

theorem Mode.le_trans {a b c : Mode} : a.le b = true → b.le c = true → a.le c = true := by
  cases a <;> cases b <;> cases c <;> simp [Mode.le]

theorem summarize_exact (body : List BodyAcc) : Exact body (summarize body) := by
  intro e he
  obtain ⟨a, ha, h⟩ := mem_map.mp (mem_eraseDups.mp (mem_filter.mp he).1)
  dsimp only at h
  split at h <;> subst e <;> assumption

private theorem kept_ancestor (j : List Acc) (a : Acc) (ha : a ∈ j) :
    ∃ e ∈ j.filter (fun e => !j.any (properCover · e)), e.slot = a.slot ∧
      e.path <+: a.path ∧ a.mode.le e.mode := by
  by_cases hit : (j.any (properCover · a)) = true
  · obtain ⟨b,hb,cover⟩ := any_eq_true.mp hit
    simp only [properCover,Bool.and_eq_true,beq_iff_eq,bne_iff_ne,isPrefixOf_iff_prefix] at cover
    obtain ⟨⟨⟨slot,ne⟩,path⟩,mode⟩ := cover
    obtain ⟨e,he,slot',path',mode'⟩ := kept_ancestor j b hb
    exact ⟨e,he,slot'.trans slot,path'.trans path,Mode.le_trans mode mode'⟩
  · exact ⟨a,mem_filter.mpr ⟨ha,by simpa using hit⟩,rfl,prefix_refl _,Mode.le_refl _⟩
termination_by a.path.length
decreasing_by
  exact Nat.lt_of_le_of_ne path.length_le (fun h => ne (path.eq_of_length h))

theorem compact_covers (xs : List Acc) (a : Acc) (ha : a ∈ xs) :
    ∃ e ∈ compact xs, e.slot = a.slot ∧ e.path <+: a.path ∧ a.mode.le e.mode = true := by
  let b := if {a with mode := Mode.W} ∈ xs then {a with mode := Mode.W} else a
  have hb : b ∈ joined xs := mem_eraseDups.mpr (mem_map.mpr ⟨a,ha,rfl⟩)
  obtain ⟨e,he,slot,path,mode⟩ := kept_ancestor _ b hb
  refine ⟨e,he,?_,?_,?_⟩
  all_goals by_cases w : {a with mode := Mode.W} ∈ xs <;> simp_all [b]
  cases ha : a.mode <;> cases he : e.mode <;> simp_all [Mode.le]
theorem summarize_covers (body : List BodyAcc) : Covers body (summarize body) :=
  compact_covers (body.map BodyAcc.effect)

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

/-- Checking the compact footprint at entry is equivalent to checking every
    body access against the same incoming set, without simulating its stores. -/
theorem entryOk_iff (pg : Prog) : entryOk pg (summarize pg.body) = true ↔
    ∀ a ∈ pg.body, clearAt pg.moved (base pg a.slot ++ a.path) = true := by
  constructor
  · intro ok a ha
    obtain ⟨e,he,hs,hp,_⟩ := summarize_covers pg.body a.effect (mem_map_of_mem ha)
    have clean := all_eq_true.1 ok e he
    unfold location at clean
    simp only [clearAt, Bool.not_eq_true', any_eq_false] at clean ⊢
    intro q hq
    intro hov
    rw [overlap_comm] at hov
    have hit := overlap_mono hov hp
    change e.slot = a.slot at hs
    rw [← hs, overlap_comm] at hit
    exact clean q hq hit
  · intro h
    apply all_eq_true.2
    intro e he
    obtain ⟨a,ha,rfl⟩ := mem_map.1 (summarize_exact pg.body e he)
    exact h a ha

/-- Each incoming or newly moved hole has a covering store before normal return. -/
private theorem covering_store {origins hs body} (ok : checkRefills origins true true hs body)
    (h : Hole) (hole : h ∈ hs.may ∨ ∃ a ∈ body, a.mode = .move ∧ a.key = h) :
    ∃ b ∈ body, b.mode.store ∧ fills b.key h := by
  induction body generalizing hs with
  | nil => simp_all [checkRefills]
  | cons a rest ih =>
    by_cases fill : a.mode.store ∧ fills a.key h
    · exact ⟨a,mem_cons_self ..,fill⟩
    · obtain ⟨b,hb,store⟩ := ih (Bool.and_eq_true_iff.mp ok).2 (by
        cases hm : a.mode <;> simp_all [Holes.step, BodyOp.update, BodyOp.store] <;> grind)
      exact ⟨b,mem_cons_of_mem _ hb,store⟩

theorem refilled_moveAsRead_covers {origins hs body}
    (ok : checkRefills origins true true hs body = true) :
    Covers body (compact (body.map moveAsRead)) := by
  intro e he
  obtain ⟨a,ha,rfl⟩ := mem_map.1 he
  by_cases hm : a.mode = .move
  · obtain ⟨b,hb,store,fill⟩ := covering_store ok a.key (Or.inr ⟨a,ha,hm,rfl⟩)
    obtain ⟨c,hc,slot,path,mode⟩ := compact_covers _ (moveAsRead b) (mem_map_of_mem hb)
    have nm : b.mode ≠ .move := fun h => by simp [h, BodyOp.store] at store
    simp only [moveAsRead, beq_iff_eq, nm, ↓reduceIte, BodyAcc.effect] at slot path mode
    obtain ⟨hs,hp⟩ := Bool.and_eq_true_iff.mp fill
    refine ⟨c,hc,slot.trans (beq_iff_eq.mp hs),path.trans (isPrefixOf_iff_prefix.mp hp),?_⟩
    cases m : b.mode <;> simp_all [BodyOp.store, BodyAcc.effect]
  · have same : moveAsRead a = a.effect := by simp [moveAsRead, hm]
    exact compact_covers _ a.effect (same ▸ mem_map_of_mem (f := moveAsRead) ha)

end Mutual
