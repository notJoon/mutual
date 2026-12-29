import Mutual.Model

/-! The footprint summary covers every body access and invents none. -/

namespace Mutual
open List

/-- Every body access is covered by a summary entry on an ancestor path with a mode at least as strong. -/
def Covers (body : List BodyAcc) (sum : List Acc) : Prop :=
  ∀ a ∈ body.map BodyAcc.effect, ∃ e ∈ sum, e.slot = a.slot ∧ e.path <+: a.path ∧ a.mode.le e.mode = true

/-- Every summary entry is the loan effect of an actual body operation. -/
def Exact (body : List BodyAcc) (sum : List Acc) : Prop := ∀ e ∈ sum, e ∈ body.map BodyAcc.effect

theorem Mode.le_refl (m : Mode) : m.le m = true := by cases m <;> rfl

theorem Mode.le_trans {a b c : Mode} : a.le b = true → b.le c = true → a.le c = true := by
  cases a <;> cases b <;> cases c <;> simp [Mode.le]

theorem Mode.le_max_left (a b : Mode) : a.le (a.max b) = true := by
  cases a <;> cases b <;> rfl

theorem Mode.le_max_right (a b : Mode) : b.le (a.max b) = true := by
  cases a <;> cases b <;> rfl

theorem Mode.max_cases (a b : Mode) : a.max b = a ∨ a.max b = b := by
  cases a <;> cases b <;> simp [Mode.max]

/-- Entries of the join come from the accumulator or the processed accesses. -/
theorem mem_joinInto {acc : List Acc} {a e : Acc} (h : e ∈ joinInto acc a) : e ∈ acc ∨ e = a := by
  unfold joinInto at h
  split at h
  · obtain ⟨x, hx, rfl⟩ := mem_map.1 h
    split
    · rename_i hxa
      simp only [Bool.and_eq_true, beq_iff_eq] at hxa
      rcases Mode.max_cases x.mode a.mode with hm | hm
      · left; rw [hm]; exact hx
      · right; cases x; cases a; simp_all
    · exact Or.inl hx
  · simpa using h

/-- Joining never loses a slot and path, and modes only grow. -/
theorem joinInto_keeps {acc : List Acc} {a e : Acc} (he : e ∈ acc) :
    ∃ e' ∈ joinInto acc a, e'.slot = e.slot ∧ e'.path = e.path ∧ e.mode.le e'.mode = true := by
  unfold joinInto
  split
  · refine ⟨if e.slot == a.slot && e.path == a.path then { e with mode := e.mode.max a.mode } else e,
      mem_map.2 ⟨e, he, rfl⟩, ?_⟩
    split <;> simp [Mode.le_refl, Mode.le_max_left]
  · exact ⟨e, mem_append_left _ he, rfl, rfl, Mode.le_refl _⟩

theorem joinInto_new (acc : List Acc) (a : Acc) :
    ∃ e' ∈ joinInto acc a, e'.slot = a.slot ∧ e'.path = a.path ∧ a.mode.le e'.mode = true := by
  unfold joinInto
  split
  · rename_i hany
    obtain ⟨x, hx, hxa⟩ := any_eq_true.1 hany
    refine ⟨{ x with mode := x.mode.max a.mode }, mem_map.2 ⟨x, hx, by simp [hxa]⟩, ?_⟩
    simp only [Bool.and_eq_true, beq_iff_eq] at hxa
    exact ⟨hxa.1, hxa.2, Mode.le_max_right _ _⟩
  · exact ⟨a, mem_append_right _ (mem_singleton_self a), rfl, rfl, Mode.le_refl _⟩

theorem foldl_join_sub {body acc : List Acc} :
    ∀ e ∈ body.foldl joinInto acc, e ∈ acc ∨ e ∈ body := by
  induction body generalizing acc with
  | nil => simp
  | cons a rest ih =>
    intro e he
    rcases ih e he with h | h
    · rcases mem_joinInto h with h' | rfl
      · exact Or.inl h'
      · exact Or.inr (mem_cons_self ..)
    · exact Or.inr (mem_cons_of_mem _ h)

theorem foldl_join_keeps {body acc : List Acc} :
    ∀ e ∈ acc, ∃ e' ∈ body.foldl joinInto acc,
      e'.slot = e.slot ∧ e'.path = e.path ∧ e.mode.le e'.mode = true := by
  induction body generalizing acc with
  | nil => intro e he; exact ⟨e, he, rfl, rfl, Mode.le_refl _⟩
  | cons a rest ih =>
    intro e he
    obtain ⟨e₁, h₁, hs₁, hp₁, hm₁⟩ := joinInto_keeps (a := a) he
    obtain ⟨e₂, h₂, hs₂, hp₂, hm₂⟩ := ih e₁ h₁
    exact ⟨e₂, h₂, hs₂.trans hs₁, hp₂.trans hp₁, Mode.le_trans hm₁ hm₂⟩

theorem foldl_join_covers {body acc : List Acc} :
    ∀ a ∈ body, ∃ e ∈ body.foldl joinInto acc,
      e.slot = a.slot ∧ e.path = a.path ∧ a.mode.le e.mode = true := by
  induction body generalizing acc with
  | nil => simp
  | cons a rest ih =>
    intro x hx
    rcases mem_cons.1 hx with rfl | hx
    · obtain ⟨e₁, h₁, hs₁, hp₁, hm₁⟩ := joinInto_new acc x
      obtain ⟨e₂, h₂, hs₂, hp₂, hm₂⟩ := foldl_join_keeps (body := rest) e₁ h₁
      exact ⟨e₂, h₂, hs₂.trans hs₁, hp₂.trans hp₁, Mode.le_trans hm₁ hm₂⟩
    · exact ih x hx

theorem summarize_exact (body : List BodyAcc) : Exact body (summarize body) := by
  intro e he
  simp only [summarize, compact, mem_filter] at he
  simpa using foldl_join_sub e he.1

/-- An entry dropped by the filter has a kept ancestor that covers it. -/
theorem filter_covers (j : List Acc) :
    ∀ n, ∀ e ∈ j, e.path.length ≤ n →
      ∃ e' ∈ j.filter (fun e => !j.any fun a =>
          a.slot == e.slot && a.path != e.path && a.path.isPrefixOf e.path && e.mode.le a.mode),
        e'.slot = e.slot ∧ e'.path <+: e.path ∧ e.mode.le e'.mode = true := by
  intro n
  induction n with
  | zero =>
    intro e he hlen
    refine ⟨e, mem_filter.2 ⟨he, ?_⟩, rfl, prefix_refl _, Mode.le_refl _⟩
    simp only [Bool.not_eq_true', any_eq_false, Bool.and_eq_true, beq_iff_eq, bne_iff_ne, ne_eq,
      isPrefixOf_iff_prefix, not_and]
    intro a _ h _
    obtain ⟨⟨_, hne⟩, hpre⟩ := h
    have : e.path = [] := length_eq_zero_iff.1 (Nat.le_zero.1 hlen)
    rw [this] at hpre hne
    exact hne (prefix_nil.1 hpre)
  | succ n ih =>
    intro e he hlen
    by_cases hkeep : (j.any fun a =>
        a.slot == e.slot && a.path != e.path && a.path.isPrefixOf e.path && e.mode.le a.mode) = true
    · obtain ⟨a, ha, hcond⟩ := any_eq_true.1 hkeep
      simp only [Bool.and_eq_true, beq_iff_eq, bne_iff_ne, ne_eq, isPrefixOf_iff_prefix] at hcond
      obtain ⟨⟨⟨hs, hne⟩, hpre⟩, hm⟩ := hcond
      have hlt : a.path.length < e.path.length := by
        have := hpre.length_le
        rcases Nat.lt_or_eq_of_le this with h | h
        · exact h
        · exact absurd (hpre.eq_of_length h) hne
      obtain ⟨e', h', hs', hp', hm'⟩ := ih a ha (by omega)
      exact ⟨e', h', hs'.trans hs, hp'.trans hpre, Mode.le_trans hm hm'⟩
    · exact ⟨e, mem_filter.2 ⟨he, by simpa using hkeep⟩, rfl, prefix_refl _, Mode.le_refl _⟩

theorem compact_covers (effects : List Acc) :
    ∀ a ∈ effects, ∃ e ∈ compact effects, e.slot = a.slot ∧ e.path <+: a.path ∧
      a.mode.le e.mode = true := by
  intro a ha
  obtain ⟨e, he, hs, hp, hm⟩ := foldl_join_covers (acc := []) a ha
  obtain ⟨e', he', hs', hp', hm'⟩ := filter_covers _ _ e he (Nat.le_refl _)
  exact ⟨e', he', hs'.trans hs, hp ▸ hp', Mode.le_trans hm hm'⟩

theorem summarize_covers (body : List BodyAcc) : Covers body (summarize body) :=
  compact_covers (body.map BodyAcc.effect)

end Mutual
