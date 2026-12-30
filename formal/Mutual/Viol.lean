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
  induction l <;> simp_all [loanBroken] <;> grind

theorem violates_iff {l : List Ev} : violates l = true ↔ Viol l := by
  induction l with
  | nil => simp [violates,Viol]
  | cons x xs ih =>
    cases x <;> simp [violates,ih,loanBroken_iff,Viol,sublist_cons_iff] <;> grind

theorem P_create {pg : Prog} {t p m} (h : Ev.create t p m ∈ pg.pre.flatMap (stmtEvs pg [])) :
    ∃ v, t = .user (.caller v) := by
  obtain ⟨st, _, hst⟩ := mem_flatMap.mp h
  cases st <;> simp_all [stmtEvs, viewLoans]

private theorem split_pair {a b : α} {xs ys : List α} :
    [a,b] <+ xs ++ ys ↔ [a,b] <+ xs ∨ (a ∈ xs ∧ b ∈ ys) ∨ [a,b] <+ ys := by
  induction xs <;> simp_all [sublist_cons_iff] <;> grind

private theorem split_triple {a b c : α} {xs ys : List α} :
    [a,b,c] <+ xs ++ ys ↔ [a,b,c] <+ xs ∨ ([a,b] <+ xs ∧ c ∈ ys) ∨
      (a ∈ xs ∧ [b,c] <+ ys) ∨ [a,b,c] <+ ys := by
  induction xs <;> simp_all [sublist_cons_iff] <;> grind only [split_pair, singleton_sublist]

theorem caller_transfer (pg : Prog) (mid hits uses : List Ev)
    (hit : ∀ v p m e, e ∈ mid → e.hits (.user (.caller v)) p m →
      ∃ x ∈ hits, x.hits (.user (.caller v)) p m)
    (use : ∀ v u, u ∈ mid → u.isUseOf (.user (.caller v)) →
      ∃ y ∈ uses ++ continuation pg (resultPlaces pg), y.isUseOf (.user (.caller v)))
    (internal : ∀ t p m e, Ev.create t p m ∈ mid → e ∈ mid → e.hits t p m →
      Viol ((hits ++ uses) ++ continuation pg (resultPlaces pg)))
    (after : ∀ t p m u, Ev.create t p m ∈ mid → u ∈ continuation pg (resultPlaces pg) → u.isUseOf t = false) :
    Viol (wrap pg mid) → Viol (wrap pg (hits ++ uses)) := by
  rintro ⟨t,p,m,e,u,he,hu,hs⟩
  simp only [wrap, wrapAt, Viol, append_assoc, split_triple, split_pair, mem_append] at *
  have pairFirst {a b : Ev} {xs : List Ev} (h : [a,b] <+ xs) : a ∈ xs := h.subset (by simp)
  have pairLast {a b : Ev} {xs : List Ev} (h : [a,b] <+ xs) : b ∈ xs := h.subset (by simp)
  have tripleFirst {a b c : Ev} {xs : List Ev} (h : [a,b,c] <+ xs) : a ∈ xs := h.subset (by simp)
  have tripleHit {a b c : Ev} {xs : List Ev} (h : [a,b,c] <+ xs) : b ∈ xs := h.subset (by simp)
  grind only [P_create]

end Mutual
