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
  | overwrite | scopeEnd | discard
  deriving DecidableEq, Repr

structure Rules where
  overwrite : Bool := true
  scopeEnd : Bool := true
  fieldMove : Bool := true
  deriving Repr

def Rules.checkDrop (r : Rules) : Reason → Bool
  | .overwrite => r.overwrite
  | .scopeEnd => r.scopeEnd
  | .discard => true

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

def Effect.residents (e : Effect) (c : Cell) : List Cell :=
  match e with
  | .keep => [c]
  | .move p => [{ c with loc := p }]
  | .copy p => [c, { c with loc := p }]
  | .consume | .drop => []

def Effect.keys (e : Effect) (k : Key) : List Key :=
  match e with
  | .keep => [k]
  | .move p => [{ k with loc := p }]
  | .copy p => [k, { k with loc := p }]
  | .consume | .drop => []

def newCells (op : Op) (next : Nat) : List Cell :=
  match op with
  | .fresh k v => [⟨k, if k.token then Int.ofNat next else v⟩]
  | _ => []

def newKeys : Op → List Key
  | .fresh k _ => [k]
  | _ => []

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

inductive Code where
  | skip | atom (op : Op) | seq (a b : Code) | branch (a b : Code) | ret | abort
  deriving Repr

inductive Flow where
  | running | returned | aborted
  deriving DecidableEq, Repr

def run (w : World) : Code → List (Flow × World)
  | .skip => [(.running, w)]
  | .atom op => [(.running, tick op w)]
  | .ret => [(.returned, tick (.release .scopeEnd none) w)]
  | .abort => [(.aborted, w)]
  | .seq a b => (run w a).flatMap fun (f, s) => if f == .running then run s b else [(f, s)]
  | .branch a b => run w a ++ run w b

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

/-- Outer none rejects. Inner none means there is no fallthrough edge. -/
abbrev Checked := Option (Option Facts)

def join : Option Facts → Option Facts → Option Facts
  | none, s | s, none => s
  | some a, some b => some ⟨a.must.filter (· ∈ b.must), (a.may ++ b.may).eraseDups⟩

def check (r : Rules) (s : Facts) : Code → Checked
  | .skip => some (some s)
  | .atom op => if allowed r s op then some (some ⟨advance op s.must, advance op s.may⟩) else none
  | .ret => if allowed r s (.release .scopeEnd none) then some none else none
  | .abort => some none
  | .seq a b => do
    let post ← check r s a
    match post with
    | none => return none
    | some t => check r t b
  | .branch a b => do return join (← check r s a) (← check r s b)

/-- Instantiated record types. The flag distinguishes generic instantiations. -/
inductive Ty where
  | int | box | token
  | record (base : Grade) (generic : Bool) (arity : Nat) (field : Fin arity → Ty)

def Ty.grade : Ty → Grade
  | .int => .copy
  | .box => .affine
  | .token => .linear
  | .record base _ n f => (List.finRange n).foldl (fun g i => g.join (f i).grade) base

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

def sequence (xs : List Code) := xs.foldr Code.seq .skip

def protect (why : Reason) (t : Ty) (p : Loc) : Code :=
  let guard := if t.grade == .linear then Code.atom (.protect why (t.keys p)) else .skip
  match t with
  | .record _ _ n f =>
    .seq guard (sequence ((List.finRange n).map fun i => protect why (f i) (p.child i)))
  | _ => guard

def release (why : Reason) (t : Ty) (p : Loc) : Code :=
  .seq (protect why t p) (sequence ((t.keys p).map fun k => .atom (.release why (some k))))

abbrev Env := List Ty

def localLoc (x : Nat) : Loc := ⟨false, ⟨x, []⟩⟩
def scratch : Loc := ⟨true, ⟨0, []⟩⟩

structure Projection where
  ty : Ty
  loc : Loc
  parents : List Key
  linearParent : Bool

def project (env : Env) (p : Place) : Option Projection := do
  let t ← env[p.localId]?
  p.path.foldlM (init := ⟨t, localLoc p.localId, [], false⟩) fun q i => do
    return ⟨← q.ty.field? i, q.loc.child i, ⟨q.loc,false⟩ :: q.parents,
      q.linearParent || q.ty.grade == .linear⟩

/-- An encoding for structural equality of instantiated record types. -/
inductive Tag where
  | int | box | token | record (base : Grade) (generic : Bool) (arity : Nat)
  deriving DecidableEq

def Ty.tags : Ty → List Tag
  | .int => [.int]
  | .box => [.box]
  | .token => [.token]
  | .record g b n f => .record g b n :: (List.finRange n).flatMap fun i => (f i).tags

def transfer (t : Ty) (src dst : Loc) (copy : Bool) : Code :=
  sequence (((t.keys src).zip (t.keys dst)).map fun (a,b) => .atom (.transfer a b.loc copy))

def detach (p : Projection) : Code :=
  if p.linearParent && p.ty.grade != .copy then .atom .fieldMove else .skip

inductive Expr where
  | fresh (type : Ty) (integer : Int := 0)
  | place (p : Place)

def evalExpr (env : Env) : Expr → Option (Ty × Code)
  | .fresh t v => if t.formed then
      some (t, sequence ((t.keys scratch).map fun k => .atom (.fresh k v))) else none
  | .place p => do
    let q ← project env p
    return (q.ty, sequence [detach q, .atom (.read (q.ty.keys q.loc)),
      transfer q.ty q.loc scratch (q.ty.grade == .copy)])

inductive Stmt where
  | skip | store (dst : Place) (rhs : Expr) | readCopy (p : Place) | consume (p : Place)
  | discard (rhs : Expr) | unpack (src : Place) (bindings : List Nat)
  | seq (a b : Stmt) | branch (a b : Stmt) | block (locals : List Ty) (body : Stmt)
  | ret | abort

def statements (xs : List Stmt) := xs.foldr Stmt.seq .skip

def checkedCode (c : Option Code) := c.getD (.atom .invalid)

def dropLocals (locals : List Ty) (start : Nat) : Code :=
  sequence (locals.zipIdx.map fun (t,i) => release .scopeEnd t (localLoc (start + i)))

/-- Return releases the entire frame, including locals of enclosing blocks. -/
private def exitGuards (env : Env) :=
  sequence (env.zipIdx.map fun (t,i) => protect .scopeEnd t (localLoc i))

def lower (env : Env) : Stmt → Code
  | .skip => .skip
  | .ret => .seq (exitGuards env) .ret
  | .abort => .abort
  | .seq a b => .seq (lower env a) (lower env b)
  | .branch a b => .branch (lower env a) (lower env b)
  | .block ts body =>
    if ts.all Ty.formed then .seq (lower (env ++ ts) body) (dropLocals ts env.length)
    else .atom .invalid
  | .store p rhs => checkedCode do
    let q ← project env p
    let (t,e) ← evalExpr env rhs
    guard (t.tags == q.ty.tags)
    return sequence [e, .atom (.read q.parents), release .overwrite t q.loc,
      transfer t scratch q.loc false]
  | .readCopy p => checkedCode do
    let q ← project env p
    guard (q.ty.grade == .copy)
    return .atom (.read (q.ty.keys q.loc))
  | .consume p => checkedCode do
    let q ← project env p
    guard (q.ty.tags == [.token])
    return .seq (detach q) (.atom (.consume ⟨q.loc,true⟩))
  | .discard rhs => checkedCode do
    let (t,e) ← evalExpr env rhs
    return .seq e (release .discard t scratch)
  | .unpack p bs => checkedCode do
    let q ← project env p
    let .record _ _ n f := q.ty | none
    guard (bs.length == n && bs.Nodup)
    let binds ← (List.finRange n).mapM fun i => do
      let x ← bs[i.val]?
      let t ← env[x]?
      guard (t.tags == (f i).tags)
      return Code.seq (release .overwrite t (localLoc x))
        (transfer t (scratch.child i) (localLoc x) false)
    return sequence ([detach q, .atom (.read (q.ty.keys q.loc)),
      transfer q.ty q.loc scratch false] ++ binds ++
      [.atom (.release .discard (some ⟨scratch,false⟩))])

def program (env : Env) (body : Stmt) : Code :=
  if env.all Ty.formed then .seq (lower env body) (lower env .ret) else .atom .invalid

def accepts (env : Env) (body : Stmt) (r : Rules := {}) :=
  (check r {} (program env body)).isSome

def executions (env : Env) (body : Stmt) := run {} (program env body)

def countToken (i : Nat) (xs : List Cell) : Nat :=
  xs.countP fun c => c.token && c.value == (i : Int)

def good (out : Flow × World) : Bool :=
  let (f,w) := out
  !w.badRead && (List.range w.next).all fun i =>
    countToken i w.dropped == 0 &&
      (if f == .aborted then countToken i w.consumed ≤ 1 else countToken i w.consumed == 1)

private def mask (w : World) := w.heap.map Cell.toKey

private def Models (s : Facts) (w : World) :=
  s.must ⊆ mask w ∧ mask w ⊆ s.may

private theorem mask_tick (op : Op) (w : World) :
    mask (tick op w) = advance op (mask w) := by
  have hn : (newCells op w.next).map Cell.toKey = newKeys op := by cases op <;> rfl
  simp only [mask, tick, advance, List.map_append, hn, List.map_flatMap, List.flatMap_map]
  congr 1
  congr 1
  funext c
  cases effect op c.toKey <;> rfl

private theorem advance_mono (op : Op) {xs ys : List Key} (h : xs ⊆ ys) :
    advance op xs ⊆ advance op ys := by
  intro k hk
  simp only [advance, List.mem_append, List.mem_flatMap] at *
  rcases hk with h' | ⟨a, ha, hk⟩
  · exact Or.inl h'
  · exact Or.inr ⟨a, h ha, hk⟩

private theorem models_tick (op : Op) (h : Models s w) :
    Models ⟨advance op s.must, advance op s.may⟩ (tick op w) := by
  unfold Models
  rw [mask_tick]
  exact ⟨advance_mono _ h.1, advance_mono _ h.2⟩

private structure Inv (w : World) : Prop where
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
      simp only [List.flatMap_cons, List.filter_cons, he, Effect.residents,
        List.countP_cons, List.nil_append, List.cons_append] at * <;>
      cases ht : c.token <;> simp_all [List.countP_cons] <;> omega

private theorem fresh_balance (op : Op) (i n : Nat) :
    countToken i (newCells op n) + (if i < n then 1 else 0) =
      (if i < (if mints op then n + 1 else n) then 1 else 0) := by
  cases op <;> simp [newCells, mints, countToken, List.countP_cons]
  rename_i k v
  by_cases h : k.token = true <;> simp [h]
  split <;> split <;> split <;> omega

private theorem inv_tick {op : Op} {b : Bool} (ok : allowed {fieldMove := b} s op = true)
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
    simpa only [tick, countToken, List.countP_append, Nat.add_eq_zero_iff] using And.intro zero (h.noDrop i)
  · intro i
    have hb := cells_balance op i w.heap safe
    have hf := fresh_balance op i w.next
    have prev := h.balance i
    change _ = (if i < (if mints op then w.next + 1 else w.next) then 1 else 0)
    rw [← hf, ← prev]
    unfold countToken at *
    simp only [tick, List.countP_append]
    omega

private def Post (t : Option Facts) (f : Flow) (w : World) : Prop :=
  Inv w ∧ match f with
  | .running => ∃ s, t = some s ∧ Models s w
  | .returned => w.heap = []
  | .aborted => True

private theorem join_models {a b : Facts} (hm : Models a w ∨ Models b w) :
    Models ⟨a.must.filter (· ∈ b.must), (a.may ++ b.may).eraseDups⟩ w := by
  constructor
  · intro k hk
    have h := List.mem_filter.mp hk
    rcases hm with ha | hb
    · exact ha.1 h.1
    · exact hb.1 (of_decide_eq_true h.2)
  · intro k hk
    apply List.mem_eraseDups.mpr
    rcases hm with ha | hb
    · exact List.mem_append_left _ (ha.2 hk)
    · exact List.mem_append_right _ (hb.2 hk)

private theorem post_join {a b : Option Facts} (h : Post a f w ∨ Post b f w) :
    Post (join a b) f w := by
  cases f <;> simp only [Post] at *
  case running =>
    rcases h with ⟨hw,s,rfl,hm⟩ | ⟨hw,s,rfl,hm⟩
    · cases b with
      | none => exact ⟨hw,s,rfl,hm⟩
      | some _ => exact ⟨hw,_,rfl,join_models (Or.inl hm)⟩
    · cases a with
      | none => exact ⟨hw,s,rfl,hm⟩
      | some _ => exact ⟨hw,_,rfl,join_models (Or.inr hm)⟩
  all_goals exact h.elim id id

private theorem check_post (c : Code) {b : Bool}
    (ok : check {fieldMove := b} s c = some t) (hw : Models s w) (hi : Inv w)
    (path : (f,v) ∈ run w c) : Post t f v := by
  induction c generalizing s t w f v with
  | skip =>
    simp [check] at ok
    obtain ⟨rfl,rfl⟩ := by simpa [run] using path
    exact ⟨hi,s,ok.symm,hw⟩
  | atom op =>
    simp only [check] at ok
    split at ok <;> simp_all only [Option.some.injEq, reduceCtorEq]
    obtain ⟨rfl,rfl⟩ := by simpa [run] using path
    exact ⟨inv_tick (by assumption) hw hi,_,ok.symm,models_tick op hw⟩
  | abort =>
    obtain ⟨rfl,rfl⟩ := by simpa [run] using path
    exact ⟨hi, trivial⟩
  | ret =>
    simp only [check] at ok
    split at ok <;> simp_all only [Option.some.injEq, reduceCtorEq]
    obtain ⟨rfl,rfl⟩ := by simpa [run] using path
    exact ⟨inv_tick (by assumption) hw hi, by simp [tick,newCells,effect,Effect.residents]⟩
  | branch a c ia ic =>
    cases ha : check {fieldMove := b} s a with
    | none => simp [check,ha] at ok
    | some postA =>
      cases hc : check {fieldMove := b} s c with
      | none => simp [check,ha,hc] at ok
      | some postC =>
        simp [check,ha,hc] at ok
        subst t
        apply post_join
        rcases List.mem_append.mp path with p | p
        · exact Or.inl (ia ha hw hi p)
        · exact Or.inr (ic hc hw hi p)
  | seq a c ia ic =>
    rcases List.mem_flatMap.mp path with ⟨⟨g,u⟩,pa,p⟩
    cases ha : check {fieldMove := b} s a with
    | none => simp [check,ha] at ok
    | some postA =>
      have h := ia ha hw hi pa
      cases g with
      | running =>
        obtain ⟨iu,z,rfl,hz⟩ := h
        exact ic (by simpa [check,ha] using ok) hz iu (by simpa using p)
      | returned | aborted =>
        obtain ⟨rfl,rfl⟩ := by simpa using p
        exact h

private theorem check_closed {b : Bool} {env : Env} {body : Stmt}
    (ok : accepts env body {fieldMove := b} = true) :
    check {fieldMove := b} {} (program env body) = some none := by
  unfold accepts program at *
  by_cases h : env.all Ty.formed = true <;> simp only [h, if_true] at ok ⊢
  · cases hc : check {fieldMove := b} {} (lower env body) with
    | none => simp [check,hc] at ok
    | some t =>
      cases t with
      | none => simp [check,hc]
      | some t =>
        simp only [check,hc,lower] at ok ⊢
        cases hd : check {fieldMove := b} t (exitGuards env) with
        | none => simp [hd] at ok
        | some z => cases z <;> simp_all
  · simp [check,allowed] at ok

/-- Token conservation also holds if projected non-Copy moves are allowed.
    A nominal record protocol is a separate property from counting token leaves. -/
theorem token_sound (fieldMove : Bool) (env : Env) (body : Stmt)
    (ok : accepts env body {fieldMove} = true) (path : (f,w) ∈ executions env body) :
    w.badRead = false ∧ ∀ i < w.next,
      countToken i w.dropped = 0 ∧ (f ≠ .aborted → countToken i w.consumed = 1) ∧
      countToken i w.consumed ≤ 1 := by
  have hi : Inv {} := ⟨rfl,fun _ => rfl,fun _ => by simp [countToken]⟩
  have h := check_post _ (check_closed ok) (w := {}) (by constructor <;> simp [mask]) hi path
  refine ⟨h.1.readOk, fun i hlt => ?_⟩
  have hb := h.1.balance i
  rw [if_pos hlt] at hb
  refine ⟨h.1.noDrop i, fun hn => ?_, by omega⟩
  cases f with
  | aborted => contradiction
  | running =>
    obtain ⟨_,h',_⟩ := h.2
    contradiction
  | returned =>
    have he : w.heap = [] := h.2
    simpa [he, countToken] using hb

theorem linear_sound (env : Env) (body : Stmt) (ok : accepts env body = true)
    (path : (f,w) ∈ executions env body) :
    w.badRead = false ∧ ∀ i < w.next,
      countToken i w.dropped = 0 ∧ (f ≠ .aborted → countToken i w.consumed = 1) ∧
      countToken i w.consumed ≤ 1 := token_sound true env body ok path

end Mutual.Linear
