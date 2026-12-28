import Mutual.Model

/-! Violations as sublists, and a transfer lemma for traces that differ only in the middle. -/

namespace Mutual
open List

/-- A loan is created, then hit by a foreign conflicting event, then its owner is used. -/
def Viol (l : List Ev) : Prop :=
  ∃ t p m e u, e.hits t p m = true ∧ u.isUseOf t = true ∧ [Ev.create t p m, e, u] <+ l

theorem pair_sublist_of_mem {x y : α} {A B : List α} (hx : x ∈ A) (hy : y ∈ B) :
    [x, y] <+ A ++ B :=
  (singleton_sublist.2 hx).append (singleton_sublist.2 hy)

theorem loanBroken_iff {t p m} {l : List Ev} :
    loanBroken t p m l = true ↔
      ∃ e u, e.hits t p m = true ∧ u.isUseOf t = true ∧ [e, u] <+ l := by
  induction l with
  | nil => simp [loanBroken]
  | cons x rest ih =>
    simp only [loanBroken, Bool.or_eq_true, Bool.and_eq_true, any_eq_true, ih]
    constructor
    · rintro (⟨hx, u, hu, hu'⟩ | ⟨e, u, he, hu, hs⟩)
      · exact ⟨x, u, hx, hu', cons_sublist_cons.2 (singleton_sublist.2 hu)⟩
      · exact ⟨e, u, he, hu, hs.cons x⟩
    · rintro ⟨e, u, he, hu, hs⟩
      rcases sublist_cons_iff.1 hs with h | ⟨r, hr, h⟩
      · exact Or.inr ⟨e, u, he, hu, h⟩
      · simp only [cons.injEq] at hr
        obtain ⟨rfl, rfl⟩ := hr
        exact Or.inl ⟨he, u, singleton_sublist.1 h, hu⟩

theorem violates_iff {l : List Ev} : violates l = true ↔ Viol l := by
  induction l with
  | nil => simp [violates, Viol]
  | cons x rest ih =>
    simp only [violates, Bool.or_eq_true, ih]
    constructor
    · rintro (h | ⟨t, p, m, e, u, he, hu, hs⟩)
      · cases x with
        | create t p m =>
          obtain ⟨e, u, he, hu, hs⟩ := loanBroken_iff.1 h
          exact ⟨t, p, m, e, u, he, hu, cons_sublist_cons.2 hs⟩
        | acc => simp at h
        | touch => simp at h
      · exact ⟨t, p, m, e, u, he, hu, hs.cons x⟩
    · rintro ⟨t, p, m, e, u, he, hu, hs⟩
      rcases sublist_cons_iff.1 hs with h | ⟨r, hr, h⟩
      · exact Or.inr ⟨t, p, m, e, u, he, hu, h⟩
      · simp only [cons.injEq] at hr
        obtain ⟨rfl, rfl⟩ := hr
        exact Or.inl (loanBroken_iff.2 ⟨e, u, he, hu, h⟩)

theorem pair_sublist_append {x y : α} {A B : List α} :
    [x, y] <+ A ++ B → [x, y] <+ A ∨ (x ∈ A ∧ y ∈ B) ∨ [x, y] <+ B := by
  intro h
  obtain ⟨l₁, l₂, heq, h₁, h₂⟩ := sublist_append_iff.1 h
  rcases l₁ with _ | ⟨a, _ | ⟨b, _ | ⟨c, l⟩⟩⟩
  · simp at heq; subst heq; exact Or.inr (Or.inr h₂)
  · simp only [singleton_append, cons.injEq] at heq
    obtain ⟨rfl, rfl⟩ := heq
    exact Or.inr (Or.inl ⟨singleton_sublist.1 h₁, singleton_sublist.1 h₂⟩)
  · simp only [cons_append, nil_append, cons.injEq] at heq
    obtain ⟨rfl, rfl, rfl⟩ := heq
    exact Or.inl h₁
  · simp at heq

theorem triple_sublist_append {x y z : α} {A B : List α} :
    [x, y, z] <+ A ++ B →
      [x, y, z] <+ A ∨ ([x, y] <+ A ∧ z ∈ B) ∨ (x ∈ A ∧ [y, z] <+ B) ∨ [x, y, z] <+ B := by
  intro h
  obtain ⟨l₁, l₂, heq, h₁, h₂⟩ := sublist_append_iff.1 h
  rcases l₁ with _ | ⟨a, _ | ⟨b, _ | ⟨c, _ | ⟨d, l⟩⟩⟩⟩
  · simp at heq; subst heq; exact Or.inr (Or.inr (Or.inr h₂))
  · simp only [singleton_append, cons.injEq] at heq
    obtain ⟨rfl, rfl⟩ := heq
    exact Or.inr (Or.inr (Or.inl ⟨singleton_sublist.1 h₁, h₂⟩))
  · simp only [cons_append, nil_append, cons.injEq] at heq
    obtain ⟨rfl, rfl, rfl⟩ := heq
    exact Or.inr (Or.inl ⟨h₁, singleton_sublist.1 h₂⟩)
  · simp only [cons_append, nil_append, cons.injEq] at heq
    obtain ⟨rfl, rfl, rfl, rfl⟩ := heq
    exact Or.inl h₁
  · simp at heq

/-- Two traces that share a prefix `P` and a suffix `Q`. Every violation of the first
    one transfers to the second when the middle parts relate as stated. -/
theorem viol_transfer {P M M' Q : List Ev}
    (hA : ∀ t p m e u, Ev.create t p m ∈ P → e.hits t p m = true → u.isUseOf t = true →
      ([e, u] <+ M ∨ (e ∈ M ∧ u ∈ Q)) →
      ∃ e' u', e'.hits t p m = true ∧ u'.isUseOf t = true ∧ [e', u'] <+ M' ++ Q)
    (hB : ∀ t p m u, Ev.create t p m ∈ P → u ∈ M → u.isUseOf t = true →
      ∃ u' ∈ M' ++ Q, u'.isUseOf t = true)
    (hC : ∀ t p m e u, e.hits t p m = true → u.isUseOf t = true →
      [Ev.create t p m, e, u] <+ M → Viol (M' ++ Q))
    (hD : ∀ t p m u, Ev.create t p m ∈ M → u ∈ Q → u.isUseOf t = false) :
    Viol (P ++ M ++ Q) → Viol (P ++ M' ++ Q) := by
  rintro ⟨t, p, m, e, u, he, hu, hs⟩
  rw [List.append_assoc] at hs ⊢
  rcases triple_sublist_append hs with h | ⟨h, hu'⟩ | ⟨hc, h⟩ | h
  · exact ⟨t, p, m, e, u, he, hu, h.trans (sublist_append_left _ _)⟩
  · rcases mem_append.1 hu' with huM | huQ
    · obtain ⟨u', hu'mem, hu'use⟩ := hB t p m u (h.subset (by simp)) huM hu
      exact ⟨t, p, m, e, u', he, hu'use,
        h.append (singleton_sublist.2 hu'mem)⟩
    · exact ⟨t, p, m, e, u, he, hu,
        h.append (singleton_sublist.2 (mem_append_right _ huQ))⟩
  · rcases pair_sublist_append h with h' | ⟨heM, huQ⟩ | h'
    · obtain ⟨e', u', he', hu', hs'⟩ := hA t p m e u hc he hu (Or.inl h')
      exact ⟨t, p, m, e', u', he', hu', (singleton_sublist.2 hc).append hs'⟩
    · obtain ⟨e', u', he', hu', hs'⟩ := hA t p m e u hc he hu (Or.inr ⟨heM, huQ⟩)
      exact ⟨t, p, m, e', u', he', hu', (singleton_sublist.2 hc).append hs'⟩
    · exact ⟨t, p, m, e, u, he, hu,
        (singleton_sublist.2 hc).append (h'.trans (sublist_append_right _ _))⟩
  · rcases triple_sublist_append h with h' | ⟨h', huQ⟩ | ⟨hc, h'⟩ | h'
    · obtain ⟨t', p', m', e', u', he', hu', hs'⟩ := hC t p m e u he hu h'
      exact ⟨t', p', m', e', u', he', hu', hs'.trans (sublist_append_right _ _)⟩
    · have := hD t p m u (h'.subset (by simp)) huQ
      simp [hu] at this
    · have huQ : u ∈ Q := h'.subset (by simp)
      have := hD t p m u hc huQ
      simp [hu] at this
    · exact ⟨t, p, m, e, u, he, hu,
        h'.trans ((sublist_append_right _ _).trans (sublist_append_right _ _))⟩

end Mutual
