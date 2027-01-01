/-! Type grades, binder constraints, and formation of ordinary data declarations. -/

namespace Mutual.Grades

inductive Grade where
  | copy | affine | linear
  deriving DecidableEq, Repr

def Grade.rank : Grade → Nat
  | .copy => 0
  | .affine => 1
  | .linear => 2

instance : LE Grade := ⟨fun a b => a.rank ≤ b.rank⟩
instance (a b : Grade) : Decidable (a ≤ b) := inferInstanceAs (Decidable (a.rank ≤ b.rank))

def Grade.join (a b : Grade) : Grade := if a ≤ b then b else a

inductive Numeric where
  | none | comparable | integer
  deriving DecidableEq, Repr

inductive Usage where
  | copy | unrestricted | any
  deriving DecidableEq, Repr

inductive View where
  | viewFree | any
  deriving DecidableEq, Repr

structure Constraint where
  numeric : Numeric := .none
  usage : Usage := .any
  view : View := .any
  deriving DecidableEq, Repr

/-- Numeric bounds imply Unrestricted and ViewFree, even on a rigid variable. -/
def Constraint.bound (c : Constraint) : Grade :=
  match c.usage with
  | .copy => .copy
  | .unrestricted => .affine
  | .any => if c.numeric == .none then .linear else .affine

def Constraint.needsViewFree (c : Constraint) : Bool :=
  c.view == .viewFree || c.numeric != .none

def functionParam : Constraint := { usage := .unrestricted }
def dataParam : Constraint := { view := .viewFree }
def captureParam : Constraint := { usage := .copy }

/-- De Bruijn index zero is the innermost binder. The index bounds all free variables. -/
inductive Ty : Nat → Type where
  | unit : Ty n
  | int : Ty n
  | bool : Ty n
  | pair (a b : Ty n) : Ty n
  | arrow (a b : Ty n) : Ty n
  | nominal (id : Nat) {arity : Nat} (args : Fin arity → Ty n) : Ty n
  | box (a : Ty n) : Ty n
  | shared (a : Ty n) : Ty n
  | exclusive (a : Ty n) : Ty n
  | var (i : Fin n) : Ty n
  | all (body : Ty (n+1)) : Ty n

structure Decl where
  grade : Grade
  arity : Nat
  fields : List (Ty arity)

abbrev Env := List Decl
/-- Stable declaration IDs are independent of the order in which the group is scanned. -/
def declAt (env : Env) (i : Nat) : Decl := env[i]?.getD ⟨.linear, 0, []⟩

abbrev Context (n : Nat) := Fin n → Constraint

def extend (head : α) (tail : Fin n → α) : Fin (n+1) → α := Fin.cases head tail

/-- Owned components stop at a loan or function signature. For a syntactic
    occurrence check, also descend through their types. An argument at a position
    `stored` rejects holds no value and is skipped. -/
def mentions (stored : Nat → Nat → Bool) (heads : Nat → Bool) (deep : Bool) (vars : Fin n → Bool) :
    Ty n → Bool
  | .unit | .bool | .int => false
  | .var i => vars i
  | .shared a | .exclusive a => deep && mentions stored heads deep vars a
  | .arrow a b =>
    deep && (mentions stored heads deep vars a || mentions stored heads deep vars b)
  | .pair a b => mentions stored heads deep vars a || mentions stored heads deep vars b
  | .box a => mentions stored heads deep vars a
  | .all a => mentions stored heads deep (extend false vars) a
  | .nominal id args =>
    heads id || (List.finRange _).any fun i => stored id i && mentions stored heads deep vars (args i)

/-- Whether some field mentions parameter `i` anywhere, as `Type::mentions` in Rust.
    A parameter no field mentions is phantom. -/
def Decl.stored (d : Decl) (i : Nat) : Bool :=
  d.fields.any (mentions (fun _ _ => true) (fun _ => false) true (·.val == i))

/-- The information needed from a component when checking its enclosing type. -/
structure Info where
  grade : Grade
  numeric : Numeric := .none
  viewFree : Bool := true
  formed : Bool := true
  deriving DecidableEq, Repr

def rigid (c : Constraint) : Info := ⟨c.bound, c.numeric, c.needsViewFree, true⟩

def Grade.joinAll (base : Grade) (grades : Fin k → Grade) :=
  (List.finRange k).foldl (fun g i => g.join (grades i)) base

variable (env : Env)

def storedAt (id i : Nat) : Bool := (declAt env id).stored i

/-- Phantom arguments do not affect the grade of a nominal type. -/
def analyze (ctx : Fin n → Info) : Ty n → Info
  | .unit | .bool => { grade := .copy, numeric := .comparable }
  | .int => { grade := .copy, numeric := .integer }
  | .var i => ctx i
  | .pair a b =>
    let x := analyze ctx a
    let y := analyze ctx b
    { grade := x.grade.join y.grade, viewFree := x.viewFree && y.viewFree,
      formed := x.formed && y.formed }
  | .arrow a b =>
    let x := analyze ctx a
    let y := analyze ctx b
    { grade := .copy, viewFree := x.viewFree && y.viewFree, formed := x.formed && y.formed }
  | .nominal id (arity := k) args =>
    let xs := fun i => analyze ctx (args i)
    let decl := env[id]?
    { grade := (declAt env id).grade.joinAll
        (fun i => if storedAt env id i then (xs i).grade else .copy),
      viewFree := (List.finRange k).all fun i => (xs i).viewFree,
      formed := decl.any (·.arity == k) &&
        (List.finRange k).all fun i => (xs i).formed && (xs i).viewFree }
  | .box a =>
    let x := analyze ctx a
    { grade := Grade.affine.join x.grade, viewFree := x.viewFree, formed := x.formed && x.viewFree }
  | .shared a => { grade := .copy, viewFree := false, formed := (analyze ctx a).formed }
  | .exclusive a => { grade := .affine, viewFree := false, formed := (analyze ctx a).formed }
  | .all body =>
    let x := analyze (extend (rigid functionParam) ctx) body
    { x with numeric := .none }

def info (ctx : Context n) := analyze env (rigid ∘ ctx)

def Numeric.accepts : Numeric → Numeric → Bool
  | .none, _ | .comparable, .comparable | .comparable, .integer | .integer, .integer => true
  | _, _ => false

def satisfies (ctx : Context n) (t : Ty n) (c : Constraint) : Bool :=
  let x := info env ctx t
  c.numeric.accepts x.numeric && decide (x.grade ≤ c.bound) && (!c.needsViewFree || x.viewFree)

/-- Actual view occurrences, independent of the constraints of free variables. -/
def viewOccurs (stored : Bool) : Ty n → Bool
  | .unit | .bool | .int | .var _ => false
  | .shared _ | .exclusive _ => true
  | .pair a b => viewOccurs stored a || viewOccurs stored b
  | .arrow a b => !stored && (viewOccurs stored a || viewOccurs stored b)
  | .nominal _ args => !stored && (List.finRange _).any fun i => viewOccurs stored (args i)
  | .box a => !stored && viewOccurs stored a
  | .all a => viewOccurs stored a

abbrev hasView (t : Ty n) := viewOccurs false t

def linearPart (deep : Bool) (ctx : Context n) :=
  mentions (storedAt env) (fun i => (declAt env i).grade == .linear) deep (fun i => (ctx i).bound == .linear)

def fieldOk (ctx : Context n) (t : Ty n) : Bool :=
  let x := info env ctx t
  x.formed && x.viewFree

def declOk (d : Decl) : Bool :=
  let param := { dataParam with usage := if d.grade == .copy then .copy else .any }
  let ctx := fun _ => param
  d.fields.all fun t =>
    fieldOk env ctx t && (d.grade != .copy || (info env ctx t).grade == .copy) &&
      (d.arity != 0 || d.grade == .linear || !linearPart env true ctx t)

def liftRen (r : Fin n → Fin m) : Fin (n+1) → Fin (m+1) := extend 0 (Fin.succ ∘ r)

private def mapVars {V : Nat → Type} (var : ∀ {m}, V m → Ty m)
    (lift : ∀ {n m}, (Fin n → V m) → Fin (n+1) → V (m+1)) (r : Fin n → V m) : Ty n → Ty m
  | .unit => .unit
  | .int => .int
  | .bool => .bool
  | .var i => var (r i)
  | .pair a b => .pair (mapVars var lift r a) (mapVars var lift r b)
  | .arrow a b => .arrow (mapVars var lift r a) (mapVars var lift r b)
  | .nominal id args => .nominal id fun i => mapVars var lift r (args i)
  | .box a => .box (mapVars var lift r a)
  | .shared a => .shared (mapVars var lift r a)
  | .exclusive a => .exclusive (mapVars var lift r a)
  | .all body => .all (mapVars var lift (lift r) body)

def rename (r : Fin n → Fin m) : Ty n → Ty m := mapVars Ty.var liftRen r

def liftSub (s : Fin n → Ty m) : Fin (n+1) → Ty (m+1) :=
  extend (.var 0) (fun i => rename Fin.succ (s i))

def subst (s : Fin n → Ty m) : Ty n → Ty m := mapVars id liftSub s

private theorem map_extend (f : α → β) (a : α) (s : Fin n → α) :
    f ∘ extend a s = extend (f a) (f ∘ s) := by
  funext i
  exact Fin.cases rfl (fun _ => rfl) i

private theorem extend_lift (x : α) (ctx : Fin m → α) (r : Fin n → Fin m) :
    extend x ctx ∘ liftRen r = extend x (ctx ∘ r) := by
  funext i
  exact Fin.cases rfl (fun _ => rfl) i

private theorem analyze_rename (ctx : Fin m → Info) (r : Fin n → Fin m) (t : Ty n) :
    analyze env ctx (rename r t) = analyze env (ctx ∘ r) t := by
  unfold rename
  induction t generalizing m <;> simp [mapVars, analyze, *, extend_lift, Function.comp_apply]

private theorem analyze_lift (ctx : Fin m → Info) (s : Fin n → Ty m) :
    analyze env (extend (rigid functionParam) ctx) ∘ liftSub s =
      extend (rigid functionParam) (analyze env ctx ∘ s) := by
  funext i
  refine Fin.cases rfl (fun j => ?_) i
  exact analyze_rename env _ Fin.succ (s j)

private theorem analyze_subst (ctx : Fin m → Info) (s : Fin n → Ty m) (t : Ty n) :
    analyze env ctx (subst s t) = analyze env (analyze env ctx ∘ s) t := by
  unfold subst
  induction t generalizing m <;> simp [mapVars, analyze, *, analyze_lift, Function.comp_apply]

/-- A join satisfies a grade bound exactly when all its inputs satisfy it. -/
theorem Grade.join_le (a b limit : Grade) : a.join b ≤ limit ↔ a ≤ limit ∧ b ≤ limit := by
  cases a <;> cases b <;> cases limit <;> decide

theorem Grade.joinAll_le (base limit : Grade) (args : Fin k → Grade) :
    base.joinAll args ≤ limit ↔ base ≤ limit ∧ ∀ i, (args i) ≤ limit := by
  suffices ∀ (is : List (Fin k)) (g : Grade),
      is.foldl (fun a i => a.join (args i)) g ≤ limit ↔
        g ≤ limit ∧ ∀ i ∈ is, (args i) ≤ limit by
    simpa [Grade.joinAll] using this (List.finRange k) base
  intro is
  induction is <;> simp_all [Grade.join_le, and_assoc]

theorem le_copy (g : Grade) : g ≤ .copy ↔ g = .copy := by cases g <;> decide

/-- An owned nominal head or variable with a non-Copy grade precludes a Copy result. -/
theorem copy_excludes (ctx : Fin n → Info) (t : Ty n)
    (heads : Nat → Bool) (vars : Fin n → Bool)
    (hn : ∀ i, heads i → (declAt env i).grade ≠ .copy)
    (hv : ∀ i, vars i → (ctx i).grade ≠ .copy)
    (hc : (analyze env ctx t).grade = .copy) : mentions (storedAt env) heads false vars t = false := by
  induction t <;> simp_all [analyze, mentions, ← le_copy, Grade.join_le, Grade.joinAll_le]
  case all body ih => exact ih _ _ (Fin.cases (by simp [extend]) hv) hc
  all_goals grind

theorem copy_no_linear (ctx : Context n) (t : Ty n)
    (h : (info env ctx t).grade = .copy) : linearPart env false ctx t = false := by
  apply copy_excludes env (rigid ∘ ctx) t _ _ _ _ h
  · intro i; cases (declAt env i).grade <;> decide
  · intro i; cases hi : (ctx i).bound <;> simp [rigid, hi]

private theorem viewFree_no_view_aux (ctx : Fin n → Info) (t : Ty n)
    (h : (analyze env ctx t).viewFree = true) : hasView t = false := by
  unfold hasView
  induction t <;> simp_all [analyze,viewOccurs] <;> grind

theorem viewFree_no_view (ctx : Context n) (t : Ty n) (c : Constraint)
    (hv : c.needsViewFree = true) (h : satisfies env ctx t c = true) : hasView t = false := by
  apply viewFree_no_view_aux env (rigid ∘ ctx)
  simp [satisfies, hv] at h
  exact h.2

theorem satisfies_copy_iff (ctx : Context n) (t : Ty n) :
    satisfies env ctx t captureParam = true ↔ (info env ctx t).grade = .copy := by
  simp [satisfies, captureParam, Constraint.bound, Constraint.needsViewFree, Numeric.accepts]
  cases (info env ctx t).grade <;> decide

private theorem extend_rel {R : α → α → Prop} {x : α} {a b : Fin n → α}
    (hx : R x x) (h : ∀ i, R (a i) (b i)) :
    ∀ i, R (extend x a i) (extend x b i) := Fin.cases hx h

private theorem join_mono {a b c d : Grade} (h : a ≤ b) (k : c ≤ d) : a.join c ≤ b.join d := by
  cases a <;> cases b <;> cases c <;> cases d <;> first | decide | contradiction

/-- Free indices whose grade contributes to this type. -/
def readsGrade (t : Ty n) (i : Fin n) := mentions (storedAt env) (fun _ => false) false (· == i) t

private theorem reads_succ (i : Fin n) :
    (fun j : Fin (n+1) => j == i.succ) = extend false (· == i) := by
  funext j
  exact Fin.cases (by simp [extend, Ne.symm (Fin.succ_ne_zero i)])
    (fun k => Bool.eq_iff_iff.mpr (by simp [extend])) j

private theorem grade_mono_read (a b : Fin n → Info) (t : Ty n)
    (h : ∀ i, readsGrade env t i = true → (a i).grade ≤ (b i).grade) :
    (analyze env a t).grade ≤ (analyze env b t).grade := by
  induction t <;> simp only [analyze]
  case pair _ _ ha hb =>
    exact join_mono (ha _ _ fun i hi => h i (by simp [readsGrade, mentions] at hi ⊢; simp [hi]))
      (hb _ _ fun i hi => h i (by simp [readsGrade, mentions] at hi ⊢; simp [hi]))
  case nominal id args ih =>
    apply List.foldl_rel (r := fun a b : Grade => a ≤ b) (Nat.le_refl _)
    intro j _ x y hxy
    refine join_mono hxy ?_
    dsimp only
    split
    · apply ih j
      exact fun i hi => h i (by simpa [readsGrade, mentions] using Exists.intro j ⟨‹_›, hi⟩)
    · exact Nat.le_refl _
  case box _ ih => exact join_mono (Nat.le_refl _) (ih _ _ h)
  case var i => exact h i (by simp [readsGrade, mentions])
  case all _ ih =>
    apply ih
    exact Fin.cases (fun _ => Nat.le_refl _)
      (fun i hi => h i (by simpa [readsGrade, mentions, reads_succ] using hi))
  all_goals exact Nat.le_refl _

private theorem grade_mono (a b : Fin n → Info) (t : Ty n)
    (h : ∀ i, (a i).grade ≤ (b i).grade) :
    (analyze env a t).grade ≤ (analyze env b t).grade :=
  grade_mono_read env a b t fun i _ => h i

theorem subst_grade (src : Context n) (dst : Context m) (s : Fin n → Ty m)
    (h : ∀ i, satisfies env dst (s i) (src i) = true) (t : Ty n) :
    (info env dst (subst s t)).grade ≤ (info env src t).grade := by
  unfold info
  rw [analyze_subst]
  apply grade_mono
  intro i
  have hi := h i
  simp only [satisfies, Bool.and_eq_true, decide_eq_true_eq] at hi
  exact hi.1.2

private theorem satisfies_var (ctx : Context n) (i : Fin n) :
    satisfies env ctx (.var i) (ctx i) = true := by
  have h : (ctx i).bound ≤ (ctx i).bound := Nat.le_refl _
  simp [satisfies, info, analyze, rigid, h]
  cases (ctx i).numeric <;> rfl

/-- Open one forall, leaving all outer variables in scope. -/
theorem instantiate_grade (ctx : Context n) (body : Ty (n+1)) (arg : Ty n)
    (h : satisfies env ctx arg functionParam = true) :
    (info env ctx (subst (extend arg Ty.var) body)).grade ≤ (info env ctx (.all body)).grade := by
  have hs : ∀ i, satisfies env ctx (extend arg Ty.var i) (extend functionParam ctx i) = true :=
    Fin.cases h (satisfies_var env ctx)
  simpa only [info, analyze, map_extend] using subst_grade env _ ctx _ hs body

/-- Both the absence of views and the formation of nested data survive refinement. -/
private def Preserves (x y : Info) := (x.viewFree → y.viewFree) ∧ (x.formed → y.formed)

private theorem analyze_preserves (a b : Fin n → Info) (t : Ty n)
    (h : ∀ i, Preserves (a i) (b i)) : Preserves (analyze env a t) (analyze env b t) := by
  induction t
  case all t ih =>
    exact ih _ _ (extend_rel (R := Preserves) (x := rigid functionParam) ⟨id,id⟩ h)
  all_goals simp_all [Preserves,analyze] <;> grind

/-- Each replacement is a formed type and meets the view requirement of its variable. -/
theorem subst_formation (src : Context n) (dst : Context m) (s : Fin n → Ty m)
    (hf : ∀ i, (info env dst (s i)).formed = true)
    (hv : ∀ i, (src i).needsViewFree = true → (info env dst (s i)).viewFree = true) (t : Ty n) :
    ((info env src t).formed = true → (info env dst (subst s t)).formed = true) ∧
    ((info env src t).viewFree = true → (info env dst (subst s t)).viewFree = true) := by
  unfold info
  rw [analyze_subst]
  have p := analyze_preserves env (rigid ∘ src) (analyze env (rigid ∘ dst) ∘ s) t
    (fun i => ⟨hv i, fun _ => hf i⟩)
  exact ⟨p.2, p.1⟩

theorem fieldOk_subst (src : Context n) (dst : Context m) (s : Fin n → Ty m)
    (hs : ∀ i, fieldOk env dst (s i) = true) (t : Ty n) (ht : fieldOk env src t = true) :
    fieldOk env dst (subst s t) = true := by
  simp only [fieldOk, Bool.and_eq_true] at *
  have p := subst_formation env src dst s (fun i => (hs i).1) (fun i _ => (hs i).2) t
  exact ⟨p.1 ht.1, p.2 ht.2⟩

/-! Unsolved metas and the accepted usage check on their final solutions. -/

structure Meta where
  constraint : Constraint := {}
  captured : Bool := false
  deriving DecidableEq, Repr

def Meta.clamp (m : Meta) : Meta :=
  { m with constraint.usage :=
      if m.constraint.usage == .any then .unrestricted else m.constraint.usage }

def Meta.grade (m : Meta) : Grade :=
  if m.captured then .copy else m.clamp.constraint.bound

/-- The stored obligation can be Linear even when inference provisionally assumes Affine. -/
def Meta.limit (m : Meta) : Grade := if m.captured then .copy else m.constraint.bound

def provisional (g : Grade) : Grade := if g == .linear then .affine else g

abbrev holdsView (t : Ty n) := viewOccurs true t

/-- After zonking, with the occurs and monotype checks discharged by the caller.
    Success includes the delayed capture diagnostic from take_errors. -/
def solve (ctx : Context n) (m : Meta) (t : Ty n) : Option (Ty n) :=
  if satisfies env ctx t m.constraint &&
      (!m.captured || (satisfies env ctx t captureParam && !holdsView t)) then some t else none

private theorem solve_ok (ctx : Context n) (m : Meta) (t : Ty n) :
    (solve env ctx m t).isSome = true ↔ satisfies env ctx t m.constraint = true ∧
      (m.captured = true → (info env ctx t).grade = .copy ∧ holdsView t = false) := by
  cases hc : m.captured <;> simp [solve, hc, satisfies_copy_iff, Option.isSome_ite]

private theorem solve_limit (ctx : Context n) (m : Meta) (t : Ty n)
    (h : (solve env ctx m t).isSome = true) : (info env ctx t).grade ≤ m.limit := by
  obtain ⟨s,cap⟩ := (solve_ok ..).mp h
  cases hm : m.captured <;> simp_all [Meta.limit,satisfies]
  decide

theorem meta_provisional (m : Meta) : provisional m.limit = m.grade := by
  obtain ⟨⟨num, u, v⟩, cap⟩ := m
  cases cap <;> cases u <;> cases num <;> rfl

theorem solve_grade (ctx : Context n) (m : Meta) (t : Ty n)
    (bounded : m.captured = true ∨ m.constraint.bound ≤ .affine)
    (h : (solve env ctx m t).isSome = true) : (info env ctx t).grade ≤ m.grade := by
  have hl : m.limit ≠ .linear := by
    rcases bounded with cap | hb
    · simp [Meta.limit, cap]
    · cases he : m.constraint.bound <;> cases cap : m.captured <;>
        simp_all [Meta.limit] <;> contradiction
  simpa [← meta_provisional, provisional, hl] using solve_limit env ctx m t h

theorem unclamped_counterexample :
    let env : Env := [⟨.linear, 0, []⟩]
    let t : Ty 0 := .nominal 0 Fin.elim0
    let m : Meta := {}
    m.grade = .affine ∧ (solve env Fin.elim0 m t).isSome = true ∧
      (info env Fin.elim0 t).grade = .linear := by decide

/-- Free indices in the earlier zonked expression type stand for its pending metas. -/
theorem repl_subst_grade (ctx : Context k) (ms : Fin n → Meta)
    (rhs : Fin n → Ty k) (t : Ty n)
    (h : ∀ i, (solve env ctx (ms i).clamp (rhs i)).isSome = true) :
    (info env ctx (subst rhs t)).grade ≤
      (analyze env (fun i => { grade := (ms i).grade }) t).grade := by
  unfold info
  rw [analyze_subst]
  exact grade_mono _ _ _ _ fun i => solve_limit env ctx (ms i).clamp (rhs i) (h i)

/-- Grade projection of constrain on a zonked RHS with pending metas. Each visited
    component inherits the tighter usage limit, including Copy from capture_site. -/
def propagate (limit : Grade) (pending : Fin n → Grade) (t : Ty n) (i : Fin n) : Grade :=
  if readsGrade env t i && decide (limit ≤ pending i) then limit else pending i

theorem propagate_le (limit : Grade) (pending : Fin n → Grade) (t : Ty n) (i : Fin n) :
    propagate env limit pending t i ≤ pending i := by
  unfold propagate
  split <;> first | exact Nat.le_refl _ | simp_all

def gradeWith (g : Fin n → Grade) (t : Ty n) : Grade :=
  (analyze env (fun i => { grade := g i }) t).grade

def solveOpen (limit : Grade) (pending : Fin n → Grade) (t : Ty n) :
    Option (Fin n → Grade) :=
  let next := propagate env limit pending t
  if gradeWith env (provisional ∘ next) t ≤ limit then some next else none

/-- Each eventual assignment respecting the forwarded limits respects the parent
    limit too. This implication composes through aliases and nested open solutions. -/
theorem solveOpen_grade (limit : Grade) (pending actual : Fin n → Grade) (t : Ty n)
    (h : solveOpen env limit pending t = some next) (ha : ∀ i, actual i ≤ next i) :
    gradeWith env actual t ≤ limit := by
  simp only [solveOpen] at h
  split at h <;> simp_all only [Option.some.injEq, reduceCtorEq]
  rename_i passed
  subst next
  cases hl : limit with
  | linear =>
    cases gradeWith env actual t <;> decide
  | copy | affine =>
    rw [← hl]
    refine Nat.le_trans ?_ passed
    apply grade_mono_read
    intro i hr
    have eq : provisional (propagate env limit pending t i) = propagate env limit pending t i := by
      cases hp : pending i <;> simp [propagate, hr, hl, hp] <;> decide
    change actual i ≤ provisional (propagate env limit pending t i)
    simpa only [eq] using ha i

/-! Concrete ROADMAP decisions. Declaration 0 is Tx, declaration 1 is a Copy wrapper. -/

private def exampleEnv : Env := [⟨.linear, 0, []⟩, ⟨.copy, 1, [.var 0]⟩]
private def tx : Ty n := .nominal 0 Fin.elim0
private def closedGrade (t : Ty 0) := (info exampleEnv Fin.elim0 t).grade
/-- Counterexamples if "component" includes every occurrence in the type syntax. -/
theorem copy_with_linear_occurrence :
    (closedGrade (.shared tx) = .copy ∧ linearPart exampleEnv true Fin.elim0 (.shared tx) = true) ∧
    (closedGrade (.arrow tx .unit) = .copy ∧
      linearPart exampleEnv true Fin.elim0 (.arrow tx .unit) = true) := by decide

/-- A phantom parameter does not affect the grade, as in `copy struct Id<b> { i: usize }`
    branding a handle with the linear `Tx`. A stored parameter still does. -/
theorem phantom_grade :
    let env : Env := [⟨.linear, 0, []⟩, ⟨.copy, 1, [.int]⟩, ⟨.copy, 1, [.var 0]⟩]
    let at_tx (id : Nat) : Ty 0 := .nominal id fun _ : Fin 1 => tx
    declOk env (declAt env 1) ∧ (info env Fin.elim0 (at_tx 1)).grade = .copy ∧
      (info env Fin.elim0 (at_tx 2)).grade = .linear := by decide

end Mutual.Grades
