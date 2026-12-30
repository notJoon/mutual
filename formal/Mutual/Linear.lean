import Mutual.Grades

/-! Linear obligations in a finite, structured command language. -/

namespace Mutual.Linear

open Mutual.Grades (Grade)

structure Place where
  localId : Nat
  path : List Nat := []
  deriving DecidableEq, Repr

/-- RHS evaluation has its own space, disjoint from every source place. -/
structure Loc where
  temp : Bool
  place : Place
  deriving DecidableEq, Repr

def Loc.child (p : Loc) (i : Nat) : Loc := { p with place.path := p.place.path ++ [i] }

structure Key where
  loc : Loc
  token : Bool := false
  deriving DecidableEq, Repr

structure Cell extends Key where
  value : Int
  deriving DecidableEq, Repr

inductive Reason where
  | overwrite | scopeEnd | discard | dropRest
  deriving DecidableEq, Repr

structure Rules where
  overwrite : Bool := true
  scopeEnd : Bool := true
  fieldMove : Bool := true
  dropRest : Bool := true
  deriving Repr

def Rules.checkDrop (r : Rules) : Reason → Bool
  | .overwrite => r.overwrite
  | .scopeEnd => r.scopeEnd
  | .discard => true
  | .dropRest => r.dropRest

/-- Records have a header and one subtree per field. Guards have no runtime effect. -/
inductive Op where
  | invalid
  | read (keys : List Key)
  | protect (why : Reason) (whole : List Key)
  | fieldMove
  | fresh (dst : Key) (value : Int)
  | transfer (src : Key) (dst : Loc) (copy : Bool)
  | consume (src : Key)
  | release (why : Reason) (key : Option Key) -- none releases the entire frame
  deriving Repr

inductive Effect where
  | keep | move (to : Loc) | copy (to : Loc) | consume | drop
  deriving DecidableEq

def effect (op : Op) (k : Key) : Effect :=
  match op with
  | .transfer src dst copy =>
    if k == src then (if copy then .copy dst else .move dst) else .keep
  | .consume src => if k == src then .consume else .keep
  | .release _ key => if key.all (· == k) then .drop else .keep
  | _ => .keep

def Effect.keys (e : Effect) (k : Key) : List Key :=
  match e with
  | .keep => [k]
  | .move p => [{ k with loc := p }]
  | .copy p => [k, { k with loc := p }]
  | .consume | .drop => []

def Effect.residents (e : Effect) (c : Cell) :=
  (e.keys c.toKey).map fun k => { c with toKey := k }

def newCells (op : Op) (next : Nat) : List Cell :=
  match op with
  | .fresh k v => [⟨k, if k.token then Int.ofNat next else v⟩]
  | _ => []

def newKeys (op : Op) := (newCells op 0).map Cell.toKey

def mints : Op → Bool
  | .fresh k _ => k.token
  | _ => false

def reads : Op → List Key
  | .read ks => ks
  | .transfer src .. | .consume src => [src]
  | _ => []

structure World where
  next : Nat := 0
  heap : List Cell := []
  consumed : List Cell := []
  dropped : List Cell := []
  badRead : Bool := false
  deriving Repr

def tick (op : Op) (w : World) : World :=
  { next := if mints op then w.next + 1 else w.next
    heap := newCells op w.next ++ w.heap.flatMap fun c => (effect op c.toKey).residents c
    consumed := w.heap.filter (fun c => effect op c.toKey == .consume) ++ w.consumed
    dropped := w.heap.filter (fun c => effect op c.toKey == .drop) ++ w.dropped
    badRead := w.badRead || !(reads op).all (fun k => w.heap.any (·.toKey == k)) }

inductive Flow where
  | running | returned | aborted
  deriving DecidableEq, Repr

/-- Lower and upper bounds on initialized paths at a reachable program point. -/
structure Facts where
  must : List Key := []
  may : List Key := []

def advance (op : Op) (ks : List Key) :=
  newKeys op ++ ks.flatMap fun k => (effect op k).keys k

def allowed (r : Rules) (s : Facts) (op : Op) : Bool :=
  (reads op).all (· ∈ s.must) && match op with
  | .invalid => false
  | .protect why whole => !(r.checkDrop why && whole.all (· ∈ s.may))
  | .fieldMove => !r.fieldMove
  | .transfer k _ copy => !(copy && k.token)
  | .release why target =>
    !(r.checkDrop why && s.may.any (fun k => k.token && target.all (· == k)))
  | _ => true

/-- Instantiated record types. The flag distinguishes generic instantiations. -/
inductive Ty where
  | int | box | token
  | record (base : Grade) (generic : Bool) (arity : Nat) (field : Fin arity → Ty)

def Ty.grade : Ty → Grade
  | .int => .copy
  | .box => .affine
  | .token => .linear
  | .record base _ _ f => base.joinAll fun i => (f i).grade

def Ty.formed : Ty → Bool
  | .record base generic n f => (List.finRange n).all fun i =>
    (f i).formed && (generic || ((f i).grade != .linear || base == .linear) &&
      (base != .copy || (f i).grade == .copy))
  | _ => true

def Ty.field? : Ty → Nat → Option Ty
  | .record _ _ n f, i => if h : i < n then some (f ⟨i,h⟩) else none
  | _, _ => none

def Ty.keys (t : Ty) (p : Loc) : List Key :=
  match t with
  | .token => [⟨p,true⟩]
  | .record _ _ n f => ⟨p,false⟩ :: (List.finRange n).flatMap fun i => (f i).keys (p.child i)
  | _ => [⟨p,false⟩]

def protect (why : Reason) (t : Ty) (p : Loc) : List Op :=
  let guard := if t.grade == .linear then [Op.protect why (t.keys p)] else []
  match t with
  | .record _ _ n f => guard ++ (List.finRange n).flatMap fun i => protect why (f i) (p.child i)
  | _ => guard

def release (why : Reason) (t : Ty) (p : Loc) :=
  protect why t p ++ (t.keys p).map fun k => Op.release why (some k)

abbrev Env := List Ty

def localLoc (x : Nat) : Loc := ⟨false, ⟨x, []⟩⟩
def scratch : Loc := ⟨true, ⟨0, []⟩⟩

structure Projection where
  ty : Ty
  loc : Loc
  parents : List Key
  linearParent : Bool

abbrev Scope := List (Nat × Ty)

def project (scope : Scope) (p : Place) : Option Projection := do
  let (id,t) ← scope[p.localId]?
  p.path.foldlM (init := ⟨t, localLoc id, [], false⟩) fun q i => do
    return ⟨← q.ty.field? i, q.loc.child i, ⟨q.loc,false⟩ :: q.parents,
      q.linearParent || q.ty.grade == .linear⟩

def Ty.same : Ty → Ty → Bool
  | .int, .int | .box, .box | .token, .token => true
  | .record a gen n f, .record b gen' m g =>
    a == b && gen == gen' && if h : n = m then
      (List.finRange n).all fun i => (f i).same (g (i.cast h)) else false
  | _, _ => false

def transfer (t : Ty) (src dst : Loc) (copy : Bool) :=
  ((t.keys src).zip (t.keys dst)).map fun (a,b) => Op.transfer a b.loc copy

def detach (p : Projection) : List Op :=
  if p.linearParent && p.ty.grade != .copy then [.fieldMove] else []

inductive Expr where
  | fresh (type : Ty) (integer : Int := 0)
  | place (p : Place)

def evalExpr (scope : Scope) : Expr → Option (Ty × List Op)
  | .fresh t v => do
    guard t.formed
    return (t, (t.keys scratch).map (.fresh · v))
  | .place p => do
    let q ← project scope p
    return (q.ty, detach q ++ [.read (q.ty.keys q.loc)] ++
      transfer q.ty q.loc scratch (q.ty.grade == .copy))

inductive Stmt where
  | store (dst : Place) (rhs : Expr) | readCopy (p : Place) | consume (p : Place)
  | discard (rhs : Expr) | unpack (src : Place) (bindings : List Nat)

def lower (scope : Scope) : Stmt → Option (List Op)
  | .store p rhs => do
    let q ← project scope p
    let (t,e) ← evalExpr scope rhs
    guard (t.same q.ty)
    return e ++ [.read q.parents] ++ release .overwrite t q.loc ++ transfer t scratch q.loc false
  | .readCopy p => do
    let q ← project scope p
    guard (q.ty.grade == .copy)
    return [.read (q.ty.keys q.loc)]
  | .consume p => do
    let q ← project scope p
    guard (q.ty.same .token)
    return detach q ++ [.consume ⟨q.loc,true⟩]
  | .discard rhs => do
    let (t,e) ← evalExpr scope rhs
    return e ++ release .discard t scratch
  | .unpack p bs => do
    let q ← project scope p
    let .record _ _ n fields := q.ty | none
    guard (bs.length == n && bs.Nodup)
    let binds ← (List.finRange n).mapM fun i => do
      let (dst,t) ← scope[← bs[i.val]?]?
      guard (t.same (fields i))
      return release .overwrite t (localLoc dst) ++
        transfer t (scratch.child i) (localLoc dst) false
    return detach q ++ [.read (q.ty.keys q.loc)] ++ transfer q.ty q.loc scratch false ++
      binds.flatten ++ [.release .discard (some ⟨scratch,false⟩)]

def countToken (i : Nat) (xs : List Cell) : Nat :=
  xs.countP fun c => c.token && c.value == (i : Int)

def good (out : Flow × World) : Bool :=
  let (f,w) := out
  !w.badRead && (List.range w.next).all fun i =>
    countToken i w.dropped == 0 &&
      (if f != .returned then countToken i w.consumed ≤ 1 else countToken i w.consumed == 1)

def mask (w : World) := w.heap.map Cell.toKey

def Models (s : Facts) (w : World) := s.must ⊆ mask w ∧ mask w ⊆ s.may

private theorem mask_tick (op : Op) (w : World) :
    mask (tick op w) = advance op (mask w) := by
  have hn : (newCells op w.next).map Cell.toKey = newKeys op := by cases op <;> rfl
  simp only [mask, tick, advance, List.map_append, hn, List.map_flatMap, List.flatMap_map]
  congr 1
  congr 1
  funext c
  cases effect op c.toKey <;> rfl

theorem advance_mono (op : Op) {xs ys : List Key} (h : xs ⊆ ys) :
    advance op xs ⊆ advance op ys := by
  intro k hk
  simp only [advance, List.mem_append, List.mem_flatMap] at *
  rcases hk with h' | ⟨a, ha, hk⟩
  · exact Or.inl h'
  · exact Or.inr ⟨a, h ha, hk⟩

theorem models_tick (op : Op) (h : Models s w) :
    Models ⟨advance op s.must, advance op s.may⟩ (tick op w) := by
  unfold Models
  rw [mask_tick]
  exact ⟨advance_mono _ h.1, advance_mono _ h.2⟩

structure Inv (w : World) : Prop where
  readOk : w.badRead = false
  noDrop : ∀ i, countToken i w.dropped = 0
  balance : ∀ i, countToken i w.heap + countToken i w.consumed = if i < w.next then 1 else 0

private theorem reads_ok {op : Op} (h : allowed r s op = true) (hw : Models s w) :
    (reads op).all (fun k => w.heap.any (·.toKey == k)) = true := by
  unfold allowed at h
  simp only [Bool.and_eq_true] at h
  have hr := h.1
  simp only [List.all_eq_true, decide_eq_true_eq] at hr
  simp only [List.all_eq_true, List.any_eq_true, beq_iff_eq]
  intro k hk
  exact List.mem_map.mp (hw.1 (hr k hk))

private theorem token_effect {op : Op} {b : Bool}
    (ok : allowed { fieldMove := b } s op = true) (hw : Models s w)
    (hc : c ∈ w.heap) (ht : c.token = true) :
    effect op c.toKey ≠ .drop ∧ ∀ dst, effect op c.toKey ≠ .copy dst := by
  have may := hw.2 (List.mem_map.mpr ⟨c,hc,rfl⟩)
  cases op <;> simp_all [effect, allowed, Rules.checkDrop]
  case transfer src dst copy =>
    split <;> simp_all
  case consume => split <;> simp
  case release why target =>
    cases why <;> simp_all <;>
      first | exact fun h => (ok _ may ht) h | grind

private theorem cells_balance (op : Op) (i : Nat) (xs : List Cell)
    (safe : ∀ c ∈ xs, c.token = true →
      effect op c.toKey ≠ .drop ∧ ∀ p, effect op c.toKey ≠ .copy p) :
    countToken i (xs.flatMap fun c => (effect op c.toKey).residents c) +
      countToken i (xs.filter fun c => effect op c.toKey == .consume) = countToken i xs := by
  induction xs with
  | nil => rfl
  | cons c cs ih =>
    have h := safe c List.mem_cons_self
    have tail := ih (fun a ha => safe a (List.mem_cons_of_mem c ha))
    unfold countToken at *
    cases he : effect op c.toKey <;>
      simp only [List.flatMap_cons, List.filter_cons, he, Effect.residents, Effect.keys,
        List.map_cons, List.map_nil,
        List.countP_cons, List.nil_append, List.cons_append] at * <;>
      cases ht : c.token <;> simp_all [List.countP_cons] <;> omega

private theorem fresh_balance (op : Op) (i n : Nat) :
    countToken i (newCells op n) + (if i < n then 1 else 0) =
      (if i < (if mints op then n + 1 else n) then 1 else 0) := by
  cases op <;> simp [newCells, mints, countToken, List.countP_cons]
  rename_i k v
  by_cases h : k.token = true <;> simp [h]
  split <;> split <;> split <;> omega

theorem inv_tick {op : Op} {b : Bool} (ok : allowed {fieldMove := b} s op = true)
    (hw : Models s w) (h : Inv w) : Inv (tick op w) := by
  have safe := fun c hc => token_effect ok hw (c := c) hc
  constructor
  · simp [tick, reads_ok ok hw, h.readOk]
  · intro i
    have zero : countToken i (w.heap.filter fun c => effect op c.toKey == .drop) = 0 := by
      apply List.countP_eq_zero.mpr
      intro c hc
      obtain ⟨hc,he⟩ := List.mem_filter.mp hc
      simp only [Bool.and_eq_true, not_and]
      exact fun ht _ => (safe _ hc ht).1 (beq_iff_eq.mp he)
    simpa only [tick, countToken, List.countP_append, Nat.add_eq_zero_iff] using
      And.intro zero (h.noDrop i)
  · intro i
    have hb := cells_balance op i w.heap safe
    have hf := fresh_balance op i w.next
    have prev := h.balance i
    change _ = (if i < (if mints op then w.next + 1 else w.next) then 1 else 0)
    rw [← hf, ← prev]
    unfold countToken at *
    simp only [tick, List.countP_append]
    omega

end Mutual.Linear
