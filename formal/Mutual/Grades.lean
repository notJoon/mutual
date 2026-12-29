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
abbrev Context (n : Nat) := Fin n → Constraint

def extend (head : α) (tail : Fin n → α) : Fin (n+1) → α := Fin.cases head tail

/-- The information needed from a component when checking its enclosing type. -/
structure Info where
  grade : Grade
  numeric : Numeric := .none
  viewFree : Bool := true
  formed : Bool := true
  deriving DecidableEq, Repr

def rigid (c : Constraint) : Info := ⟨c.bound, c.numeric, c.needsViewFree, true⟩

def nominalGrade (base : Grade) (args : Fin k → Info) : Grade :=
  (List.finRange k).foldl (fun g i => g.join (args i).grade) base

def analyze (env : Env) (ctx : Fin n → Info) : Ty n → Info
  | .unit | .bool => { grade := .copy, numeric := .comparable }
  | .int => { grade := .copy, numeric := .integer }
  | .var i => ctx i
  | .pair a b =>
    let x := analyze env ctx a
    let y := analyze env ctx b
    { grade := x.grade.join y.grade, viewFree := x.viewFree && y.viewFree,
      formed := x.formed && y.formed }
  | .arrow a b =>
    let x := analyze env ctx a
    let y := analyze env ctx b
    { grade := .copy, viewFree := x.viewFree && y.viewFree, formed := x.formed && y.formed }
  | .nominal id (arity := k) args =>
    let xs := fun i => analyze env ctx (args i)
    let decl := env[id]?
    { grade := nominalGrade ((decl.map Decl.grade).getD .linear) xs,
      viewFree := (List.finRange k).all fun i => (xs i).viewFree,
      formed := decl.any (·.arity == k) && (List.finRange k).all fun i => (xs i).formed && (xs i).viewFree }
  | .box a =>
    let x := analyze env ctx a
    { grade := Grade.affine.join x.grade, viewFree := x.viewFree, formed := x.formed && x.viewFree }
  | .shared a => { grade := .copy, viewFree := false, formed := (analyze env ctx a).formed }
  | .exclusive a => { grade := .affine, viewFree := false, formed := (analyze env ctx a).formed }
  | .all body =>
    let x := analyze env (extend (rigid functionParam) ctx) body
    { x with numeric := .none }

def info (env : Env) (ctx : Context n) := analyze env (rigid ∘ ctx)

def Numeric.accepts : Numeric → Numeric → Bool
  | .none, _ | .comparable, .comparable | .comparable, .integer | .integer, .integer => true
  | _, _ => false

def satisfies (env : Env) (ctx : Context n) (t : Ty n) (c : Constraint) : Bool :=
  let x := info env ctx t
  c.numeric.accepts x.numeric && decide (x.grade ≤ c.bound) && (!c.needsViewFree || x.viewFree)

/-- Actual view occurrences, independent of the constraints of free variables. -/
def hasView : Ty n → Bool
  | .unit | .bool | .int | .var _ => false
  | .shared _ | .exclusive _ => true
  | .pair a b | .arrow a b => hasView a || hasView b
  | .nominal _ args => (List.finRange _).any fun i => hasView (args i)
  | .box a | .all a => hasView a

/-- Owned components stop at a loan or function signature. For a syntactic
    occurrence check, also descend through their types. -/
def linearPart (env : Env) (deep : Bool) (ctx : Context n) : Ty n → Bool
  | .unit | .bool | .int => false
  | .var i => (ctx i).bound == .linear
  | .shared a | .exclusive a => deep && linearPart env deep ctx a
  | .arrow a b => deep && (linearPart env deep ctx a || linearPart env deep ctx b)
  | .pair a b => linearPart env deep ctx a || linearPart env deep ctx b
  | .box a => linearPart env deep ctx a
  | .all a => linearPart env deep (extend functionParam ctx) a
  | .nominal id args =>
    ((env[id]?.map Decl.grade).getD .linear == .linear) ||
      (List.finRange _).any fun i => linearPart env deep ctx (args i)

def fieldOk (env : Env) (ctx : Context n) (t : Ty n) : Bool :=
  let x := info env ctx t
  x.formed && x.viewFree

def declOk (env : Env) (d : Decl) : Bool :=
  let param := { dataParam with usage := if d.grade == .copy then .copy else .any }
  let ctx := fun _ => param
  d.fields.all fun t =>
    fieldOk env ctx t && (d.grade != .copy || (info env ctx t).grade == .copy) &&
      (d.arity != 0 || d.grade == .linear || !linearPart env true ctx t)

def liftRen (r : Fin n → Fin m) : Fin (n+1) → Fin (m+1) := extend 0 (Fin.succ ∘ r)

def rename (r : Fin n → Fin m) : Ty n → Ty m
  | .unit => .unit
  | .int => .int
  | .bool => .bool
  | .var i => .var (r i)
  | .pair a b => .pair (rename r a) (rename r b)
  | .arrow a b => .arrow (rename r a) (rename r b)
  | .nominal id args => .nominal id fun i => rename r (args i)
  | .box a => .box (rename r a)
  | .shared a => .shared (rename r a)
  | .exclusive a => .exclusive (rename r a)
  | .all body => .all (rename (liftRen r) body)

def liftSub (s : Fin n → Ty m) : Fin (n+1) → Ty (m+1) :=
  extend (.var 0) (fun i => rename Fin.succ (s i))

def subst (s : Fin n → Ty m) : Ty n → Ty m
  | .unit => .unit
  | .int => .int
  | .bool => .bool
  | .var i => s i
  | .pair a b => .pair (subst s a) (subst s b)
  | .arrow a b => .arrow (subst s a) (subst s b)
  | .nominal id args => .nominal id fun i => subst s (args i)
  | .box a => .box (subst s a)
  | .shared a => .shared (subst s a)
  | .exclusive a => .exclusive (subst s a)
  | .all body => .all (subst (liftSub s) body)

private theorem map_extend (f : α → β) (a : α) (s : Fin n → α) :
    f ∘ extend a s = extend (f a) (f ∘ s) := by
  funext i
  exact Fin.cases rfl (fun _ => rfl) i

private theorem extend_lift (x : α) (ctx : Fin m → α) (r : Fin n → Fin m) :
    extend x ctx ∘ liftRen r = extend x (ctx ∘ r) := by
  funext i
  exact Fin.cases rfl (fun _ => rfl) i

private theorem analyze_rename (env : Env) (ctx : Fin m → Info) (r : Fin n → Fin m) (t : Ty n) :
    analyze env ctx (rename r t) = analyze env (ctx ∘ r) t := by
  induction t generalizing m <;> simp [rename, analyze, *, extend_lift, Function.comp_apply]

private theorem analyze_lift (env : Env) (ctx : Fin m → Info) (s : Fin n → Ty m) :
    analyze env (extend (rigid functionParam) ctx) ∘ liftSub s =
      extend (rigid functionParam) (analyze env ctx ∘ s) := by
  funext i
  refine Fin.cases rfl (fun j => ?_) i
  exact analyze_rename env _ Fin.succ (s j)

private theorem analyze_subst (env : Env) (ctx : Fin m → Info) (s : Fin n → Ty m) (t : Ty n) :
    analyze env ctx (subst s t) = analyze env (analyze env ctx ∘ s) t := by
  induction t generalizing m <;> simp [subst, analyze, *, analyze_lift, Function.comp_apply]

private theorem join_linear (a b : Grade) :
    (a.join b == .linear) = ((a == .linear) || (b == .linear)) := by
  cases a <;> cases b <;> decide

private theorem fold_linear (is : List ι) (f : ι → Info) (g : Grade) :
    (is.foldl (fun a i => a.join (f i).grade) g == .linear) =
      ((g == .linear) || is.any fun i => (f i).grade == .linear) := by
  induction is generalizing g with
  | nil => simp
  | cons i is ih => simp [ih, join_linear, Bool.or_assoc]

private theorem owned_linear (env : Env) (ctx : Context n) (t : Ty n) :
    linearPart env false ctx t = ((info env ctx t).grade == .linear) := by
  induction t <;> simp_all [linearPart, info, analyze, rigid, join_linear, nominalGrade,
    fold_linear, map_extend, Function.comp_apply]

/-- A Copy value has no owned linear component. Signatures and referents are not owned. -/
theorem copy_no_linear (env : Env) (ctx : Context n) (t : Ty n) (h : (info env ctx t).grade = .copy) :
    linearPart env false ctx t = false := by
  rw [owned_linear, h]
  decide

private theorem viewFree_no_view_aux (env : Env) (ctx : Fin n → Info) (t : Ty n)
    (h : (analyze env ctx t).viewFree = true) : hasView t = false := by
  induction t <;> simp_all [analyze, hasView, List.all_eq_true, List.any_eq_false]
  case pair _ _ ha hb | arrow _ _ ha hb => exact ⟨ha _ h.1, hb _ h.2⟩
  case nominal _ _ ih => exact fun i => ih i _ (h i)
  case box _ ih | all _ ih => exact ih _ h

theorem viewFree_no_view (env : Env) (ctx : Context n) (t : Ty n) (c : Constraint)
    (hv : c.needsViewFree = true) (h : satisfies env ctx t c = true) : hasView t = false := by
  apply viewFree_no_view_aux env (rigid ∘ ctx)
  simp [satisfies, hv] at h
  exact h.2

theorem satisfies_copy_iff (env : Env) (ctx : Context n) (t : Ty n) :
    satisfies env ctx t captureParam = true ↔ (info env ctx t).grade = .copy := by
  simp [satisfies, captureParam, Constraint.bound, Constraint.needsViewFree, Numeric.accepts]
  cases (info env ctx t).grade <;> decide

private theorem extend_rel {R : α → α → Prop} {x : α} {a b : Fin n → α}
    (hx : R x x) (h : ∀ i, R (a i) (b i)) :
    ∀ i, R (extend x a i) (extend x b i) := Fin.cases hx h

private theorem join_mono {a b c d : Grade} (h : a ≤ b) (k : c ≤ d) : a.join c ≤ b.join d := by
  cases a <;> cases b <;> cases c <;> cases d <;> first | decide | contradiction

private theorem fold_mono (is : List ι) (a b : ι → Info) (h : ∀ i, (a i).grade ≤ (b i).grade)
    (x y : Grade) (hg : x ≤ y) :
    is.foldl (fun g i => g.join (a i).grade) x ≤ is.foldl (fun g i => g.join (b i).grade) y := by
  induction is generalizing x y with
  | nil => exact hg
  | cons i is ih => exact ih _ _ (join_mono hg (h i))

private theorem grade_mono (env : Env) (a b : Fin n → Info) (t : Ty n)
    (h : ∀ i, (a i).grade ≤ (b i).grade) :
    (analyze env a t).grade ≤ (analyze env b t).grade := by
  induction t <;> simp only [analyze]
  case pair _ _ ha hb => exact join_mono (ha _ _ h) (hb _ _ h)
  case nominal _ _ ih => exact fold_mono _ _ _ (fun i => ih i _ _ h) _ _ (Nat.le_refl _)
  case box _ ih => exact join_mono (Nat.le_refl _) (ih _ _ h)
  case var i => exact h i
  case all _ ih =>
    exact ih _ _ (extend_rel (R := fun x y : Info => x.grade ≤ y.grade) (Nat.le_refl _) h)
  all_goals exact Nat.le_refl _

theorem subst_grade (env : Env) (src : Context n) (dst : Context m) (s : Fin n → Ty m)
    (h : ∀ i, satisfies env dst (s i) (src i) = true) (t : Ty n) :
    (info env dst (subst s t)).grade ≤ (info env src t).grade := by
  unfold info
  rw [analyze_subst]
  apply grade_mono
  intro i
  have hi := h i
  simp only [satisfies, Bool.and_eq_true, decide_eq_true_eq] at hi
  exact hi.1.2

private theorem satisfies_var (env : Env) (ctx : Context n) (i : Fin n) :
    satisfies env ctx (.var i) (ctx i) = true := by
  have h : (ctx i).bound ≤ (ctx i).bound := Nat.le_refl _
  simp [satisfies, info, analyze, rigid, h]
  cases (ctx i).numeric <;> rfl

/-- Open one forall, leaving all outer variables in scope. -/
theorem instantiate_grade (env : Env) (ctx : Context n) (body : Ty (n+1)) (arg : Ty n)
    (h : satisfies env ctx arg functionParam = true) :
    (info env ctx (subst (extend arg Ty.var) body)).grade ≤ (info env ctx (.all body)).grade := by
  have hs : ∀ i, satisfies env ctx (extend arg Ty.var i) (extend functionParam ctx i) = true :=
    Fin.cases h (satisfies_var env ctx)
  simpa only [info, analyze, map_extend] using subst_grade env _ ctx _ hs body

/-- Both the absence of views and the formation of nested data survive refinement. -/
private structure Preserves (x y : Info) : Prop where
  views : x.viewFree = true → y.viewFree = true
  formed : x.formed = true → y.formed = true

private theorem analyze_preserves (env : Env) (a b : Fin n → Info) (t : Ty n)
    (h : ∀ i, Preserves (a i) (b i)) : Preserves (analyze env a t) (analyze env b t) := by
  induction t
  case unit | int | bool => exact ⟨id, id⟩
  case var i => exact h i
  case pair _ _ ha hb | arrow _ _ ha hb =>
    have x := ha _ _ h
    have y := hb _ _ h
    constructor <;> simp only [analyze, Bool.and_eq_true]
    · exact fun ⟨u, v⟩ => ⟨x.views u, y.views v⟩
    · exact fun ⟨u, v⟩ => ⟨x.formed u, y.formed v⟩
  case nominal _ _ ih =>
    constructor <;> simp only [analyze, Bool.and_eq_true, List.all_eq_true]
    · exact fun hs i hi => (ih i _ _ h).views (hs i hi)
    · exact fun ⟨hd, hs⟩ => ⟨hd, fun i hi =>
        ⟨(ih i _ _ h).formed (hs i hi).1, (ih i _ _ h).views (hs i hi).2⟩⟩
  case box _ ih =>
    have x := ih _ _ h
    constructor
    · exact x.views
    · simp only [analyze, Bool.and_eq_true]
      exact fun ⟨u, v⟩ => ⟨x.formed u, x.views v⟩
  case shared _ ih | exclusive _ ih => exact ⟨id, (ih _ _ h).formed⟩
  case all _ ih =>
    have x := ih _ _ (extend_rel (R := Preserves) (x := rigid functionParam) ⟨id, id⟩ h)
    exact ⟨x.views, x.formed⟩

/-- Each replacement is a formed type and meets the view requirement of its variable. -/
theorem subst_formation (env : Env) (src : Context n) (dst : Context m) (s : Fin n → Ty m)
    (hf : ∀ i, (info env dst (s i)).formed = true)
    (hv : ∀ i, (src i).needsViewFree = true → (info env dst (s i)).viewFree = true) (t : Ty n) :
    ((info env src t).formed = true → (info env dst (subst s t)).formed = true) ∧
    ((info env src t).viewFree = true → (info env dst (subst s t)).viewFree = true) := by
  unfold info
  rw [analyze_subst]
  have p := analyze_preserves env (rigid ∘ src) (analyze env (rigid ∘ dst) ∘ s) t
    (fun i => ⟨hv i, fun _ => hf i⟩)
  exact ⟨p.formed, p.views⟩

theorem fieldOk_subst (env : Env) (src : Context n) (dst : Context m) (s : Fin n → Ty m)
    (hs : ∀ i, fieldOk env dst (s i) = true) (t : Ty n) (ht : fieldOk env src t = true) :
    fieldOk env dst (subst s t) = true := by
  simp only [fieldOk, Bool.and_eq_true] at *
  have p := subst_formation env src dst s (fun i => (hs i).1) (fun i _ => (hs i).2) t
  exact ⟨p.1 ht.1, p.2 ht.2⟩

/-! Concrete ROADMAP decisions. Declaration 0 is Tx, declaration 1 is a Copy wrapper. -/

private def exampleEnv : Env := [⟨.linear, 0, []⟩, ⟨.copy, 1, [.var 0]⟩]
private def tx : Ty n := .nominal 0 Fin.elim0
private def closedGrade (t : Ty 0) := (info exampleEnv Fin.elim0 t).grade

example : closedGrade (.all (.pair (.arrow (.var 0) (.var 0)) tx)) = .linear := by decide
example : closedGrade (.all (.arrow (.pair (.arrow (.var 0) (.var 0)) (.var 0)) (.var 0))) =
    .copy := by decide
example : closedGrade (.box tx) = .linear := by decide
example : closedGrade (.pair .int tx) = .linear := by decide

example : declOk exampleEnv ⟨.copy, 0, [.box .int]⟩ = false := by decide
example : declOk exampleEnv ⟨.copy, 1, [.var 0]⟩ = true := by decide
example : closedGrade (.nominal 1 (fun _ : Fin 1 => tx)) = .linear := by decide
example : declOk exampleEnv ⟨.affine, 0, [.all (.pair (.arrow .int .int) tx)]⟩ = false := by decide
example : declOk exampleEnv ⟨.linear, 0, [.all (.pair (.arrow .int .int) tx)]⟩ = true := by decide
example : declOk exampleEnv ⟨.linear, 0, [.shared .int]⟩ = false := by decide
example : (info exampleEnv Fin.elim0 (.nominal 1 (fun _ : Fin 1 => .shared .int))).formed =
    false := by decide

example : satisfies exampleEnv Fin.elim0 (.shared .int) functionParam = true ∧
    satisfies exampleEnv Fin.elim0 tx functionParam = false := by decide
example : satisfies exampleEnv Fin.elim0 tx dataParam = true ∧
    satisfies exampleEnv Fin.elim0 (.shared .int) dataParam = false := by decide
example : (info exampleEnv (fun _ : Fin 1 => { numeric := .comparable }) (.var 0)).grade =
    .affine := by decide

/-- Counterexamples if "component" includes every occurrence in the type syntax. -/
theorem copy_with_linear_occurrence :
    (closedGrade (.shared tx) = .copy ∧ linearPart exampleEnv true Fin.elim0 (.shared tx) = true) ∧
    (closedGrade (.arrow tx .unit) = .copy ∧
      linearPart exampleEnv true Fin.elim0 (.arrow tx .unit) = true) := by decide

end Mutual.Grades
