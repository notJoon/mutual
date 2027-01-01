import Mutual.Grades

namespace Mutual.Grades

abbrev LinearSet := Nat → Bool

variable (env : Env)

def initial : LinearSet := fun i => (declAt env i).grade == .linear

def forced (s : LinearSet) (i : Nat) : Bool :=
  let d := declAt env i
  d.fields.any (mentions (storedAt env) s (d.arity == 0) (fun _ => false))

def insertLinear (s : LinearSet) (i : Nat) : LinearSet := fun j => j == i || s j

theorem promotion_decreases (todo : List Nat) (picked : todo.find? p = some i) :
    (todo.erase i).length + 1 = todo.length := by
  grind

/-- The remaining scan order omits already promoted declarations. An error carries
    the first offending ID, as LinearField carries its source span in Rust. -/
def promote (todo : List Nat) (s : LinearSet) : Except Nat LinearSet :=
  match _h : todo.find? (fun i => !s i && forced env s i) with
  | none => .ok s
  | some i =>
    if (declAt env i).arity == 0 then .error i
    else promote (todo.erase i) (insertLinear s i)
termination_by todo.length
decreasing_by
  have := promotion_decreases todo _h
  omega

def Included (s t : LinearSet) : Prop := ∀ i, s i = true → t i = true

private theorem mentions_mono (h : Included s u) (stored : Nat → Nat → Bool) (deep : Bool)
    (ctx : Fin n → Bool) (t : Ty n) :
    mentions stored s deep ctx t = true → mentions stored u deep ctx t = true := by
  unfold Included at h
  induction t <;> simp_all [mentions, List.any_eq_true]
  all_goals grind

private theorem forced_mono (h : Included s u) (i : Nat) :
    forced env s i = true → forced env u i = true := by
  simp only [forced, List.any_eq_true]
  exact fun ⟨t, hm, ht⟩ => ⟨t, hm, mentions_mono h _ _ _ t ht⟩

/-- A permissible fixed point keeps the initial linear heads, adds only generic
    members of this group, and leaves no declaration requiring action. -/
structure Fixed (order : List Nat) (s u : LinearSet) : Prop where
  containsStart : Included s u
  added : ∀ i, u i = true → s i = false → i ∈ order ∧ (declAt env i).arity ≠ 0
  closed : ∀ i ∈ order, forced env u i = true → u i = true

private theorem fixed_step (order : List Nat) (s u : LinearSet)
    (hi : i ∈ order) (hg : (declAt env i).arity ≠ 0) (hf : forced env s i = true) :
    Fixed env (order.erase i) (insertLinear s i) u ↔ Fixed env order s u := by
  constructor <;> intro f
  · obtain ⟨start,added,closed⟩ := f
    have ui := start i (by simp [insertLinear])
    constructor <;> simp_all [Included,insertLinear] <;> grind [List.mem_of_mem_erase]
  · have ui := f.closed i hi (forced_mono env f.containsStart i hf)
    obtain ⟨start,added,closed⟩ := f
    constructor <;> simp_all [Included,insertLinear] <;> grind [List.mem_of_mem_erase]

def LeastFixed (order : List Nat) (s u : LinearSet) : Prop :=
  Fixed env order s u ∧ ∀ v, Fixed env order s v → Included u v

/-- Total correctness, including early LinearField exits. The termination measure
    in promote drops by one on each promotion, even when references are cyclic. -/
theorem promote_spec (order : List Nat) (s : LinearSet) :
    match promote env order s with
    | .ok u => LeastFixed env order s u
    | .error _ => ∀ u, ¬Fixed env order s u := by
  induction order, s using promote.induct env with
  | case1 todo s hn =>
    rw [show promote env todo s = .ok s by rw [promote]; split <;> simp_all]
    have stop := List.find?_eq_none.mp hn
    exact ⟨⟨fun _ => id,by grind,by grind⟩,fun _ f => f.containsStart⟩
  | case2 todo s i he hz =>
    rw [show promote env todo s = .error i by rw [promote]; split <;> simp_all]
    intro u f
    have hi := List.mem_of_find?_eq_some he
    have hit := List.find?_some he
    have picked := Bool.and_eq_true_iff.mp hit
    have ui := f.closed i hi (forced_mono env f.containsStart i picked.2)
    exact (f.added i ui (by simpa using picked.1)).2 (by simpa using hz)
  | case3 todo s i he hg ih =>
    rw [show promote env todo s = promote env (todo.erase i) (insertLinear s i) by
      rw [promote]; split <;> simp_all]
    have hit := List.find?_some he
    have step := fun u => fixed_step env todo s u (List.mem_of_find?_eq_some he)
      (by simpa using hg) (Bool.and_eq_true_iff.mp hit).2
    cases hr : promote env (todo.erase i) (insertLinear s i) <;>
      rw [hr] at ih <;> simpa only [LeastFixed, step] using ih

private theorem fixed_perm {env : Env} (hp : a.Perm b) : Fixed env a s u ↔ Fixed env b s u := by
  constructor <;> rintro ⟨start,added,closed⟩ <;> constructor <;> grind [hp.mem_iff]

/-- Equality of the grade map on success, or LinearField in both orders.
    When several declarations are invalid their diagnostic IDs can differ. -/
theorem promote_perm (hp : a.Perm b) (s : LinearSet) :
    (promote env a s).toOption = (promote env b s).toOption := by
  have ha := promote_spec env a s
  have hb := promote_spec env b s
  cases ea : promote env a s <;> cases eb : promote env b s <;> rw [ea] at ha <;> rw [eb] at hb
  case error.error => rfl
  case error.ok u => exact False.elim (ha _ ((fixed_perm hp).mpr hb.1))
  case ok.error => exact False.elim (hb _ ((fixed_perm hp).mp ha.1))
  case ok.ok u v =>
    congr 1
    have huv := ha.2 _ ((fixed_perm hp).mpr hb.1)
    have hvu := hb.2 _ ((fixed_perm hp).mp ha.1)
    have eq : u = v := by
      funext i
      cases hu : u i <;> cases hv : v i <;> simp_all [Included]
    rw [eq]

def nonCopy : LinearSet := fun i => (declAt env i).grade != .copy

def copyDataParam : Constraint := { dataParam with usage := .copy }

/-- Rust checks these fields in the original grade environment before any promotion.
    Numeric and view requirements have no effect on the grade of a Copy parameter. -/
abbrev CopyChecked (group : List Nat) : Prop :=
  ∀ i ∈ group, (declAt env i).grade = .copy →
    ∀ t ∈ (declAt env i).fields, (info env (fun _ => copyDataParam) t).grade = .copy

/-- At every step, a generic candidate with fixed linearity fails the original Copy field test. -/
theorem forced_not_copy_fields (s : LinearSet) (hs : Included s (nonCopy env))
    (hg : (declAt env i).arity ≠ 0) (hf : forced env s i = true) :
    ∃ t ∈ (declAt env i).fields, (info env (fun _ => copyDataParam) t).grade ≠ .copy := by
  obtain ⟨t, ht, hm⟩ := List.any_eq_true.mp hf
  refine ⟨t, ht, fun hc => ?_⟩
  have hit := mentions_mono hs _ _ _ t hm
  have shallow : ((declAt env i).arity == 0) = false := by simpa using hg
  rw [shallow, copy_excludes env _ t (nonCopy env) (fun _ => false)
      (by simp [nonCopy]) (by simp) hc] at hit
  contradiction

theorem forced_rejects_copy (s : LinearSet) (hs : Included s (nonCopy env))
    (hg : (declAt env i).arity ≠ 0) (hf : forced env s i = true) :
    declOk env { (declAt env i) with grade := .copy } = false := by
  obtain ⟨t, ht, hgrade⟩ := forced_not_copy_fields env s hs hg hf
  apply Bool.eq_false_iff.mpr
  intro ok
  have field := List.all_eq_true.mp ok t ht
  simp [copyDataParam] at hgrade
  simp [hgrade] at field

theorem promote_only_affine (order : List Nat) (hc : CopyChecked env order)
    (hr : promote env order (initial env) = .ok u) (i : Nat) :
    (initial env i = true → u i = true) ∧
    (u i = true → initial env i = false → (declAt env i).grade = .affine ∧
      i ∈ order ∧ (declAt env i).arity ≠ 0) := by
  have spec := promote_spec env order (initial env)
  rw [hr] at spec
  -- Intersect the least fixed point with the declarations eligible to become linear.
  let eligible : LinearSet := fun j => u j && nonCopy env j
  have bound := spec.2 eligible (by
    constructor
    · intro j hj
      have hu := spec.1.containsStart j hj
      cases h : (declAt env j).grade <;> simp_all [eligible, initial, nonCopy]
    · intro j hj; exact spec.1.added j (Bool.and_eq_true_iff.mp hj).1
    · intro j hj forced
      have hu := spec.1.closed j hj (forced_mono env (s := eligible)
        (fun _ h => (Bool.and_eq_true_iff.mp h).1) j forced)
      refine Bool.and_eq_true_iff.mpr ⟨hu, ?_⟩
      apply bne_iff_ne.mpr
      intro copy
      have generic := (spec.1.added j hu (by simp [initial, copy])).2
      obtain ⟨t,ht,bad⟩ := forced_not_copy_fields env eligible
        (fun _ h => (Bool.and_eq_true_iff.mp h).2) generic forced
      exact bad (hc j hj copy t ht))
  refine ⟨spec.1.containsStart i, fun hu hi => ⟨?_, spec.1.added i hu hi⟩⟩
  have hnc := (Bool.and_eq_true_iff.mp (bound i hu)).2
  cases h : (declAt env i).grade <;> simp_all [initial, nonCopy]

end Mutual.Grades
