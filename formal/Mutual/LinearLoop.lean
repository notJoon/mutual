import Mutual.Linear

/-! Block-entry move analysis. Token numbers belong to the execution, so the
    finite graph propagates possible locations, never the allocation counter. -/
namespace Mutual.Linear.CFG

inductive Dead where
  | moved | uninit
  deriving DecidableEq, Repr

inductive Flag where
  | reachable | dead (k : Key) (why : Dead) | held (k : Key) | live (root : Loc)
  deriving DecidableEq, Repr

/-- The uninitialized diagnostic takes precedence over a possible move. -/
def deadAt (fs : List Flag) (k : Key) : Option Dead :=
  if .dead k .uninit ∈ fs then some .uninit
  else if .dead k .moved ∈ fs then some .moved else none

def Dead.join : Option Dead → Option Dead → Option Dead
  | some .uninit, _ | _, some .uninit => some .uninit
  | some .moved, _ | _, some .moved => some .moved
  | none, none => none

theorem deadAt_join (a b : List Flag) (k : Key) :
    deadAt (a ++ b) k = Dead.join (deadAt a k) (deadAt b k) := by
  by_cases ha : .dead k .uninit ∈ a <;> by_cases hb : .dead k .uninit ∈ b <;>
    by_cases ma : .dead k .moved ∈ a <;> by_cases mb : .dead k .moved ∈ b <;>
    simp [deadAt,ha,hb,ma,mb,Dead.join]

def footprint : Op → List Key
  | .fresh k _ | .consume k | .release _ (some k) => [k]
  | .transfer k dst _ => [k, {k with loc := dst}]
  | .protect _ ks | .read ks => ks
  | _ => []

/-- An iterator edge tests the next occupied slot in array order. On exhaustion
    every element slot is empty. Only this edge retires the iterator header. -/
structure Edge where
  empty : List Key := []
  full : Option Key := none
  ops : List Op := []
  dest : Option Nat := none
  abort : Bool := false
  deriving Repr

abbrev Graph := List (List Edge)

def edgeKeys (e : Edge) := e.empty ++ e.full.toList ++ e.ops.flatMap footprint

def keys (g : Graph) := (g.flatMap (·.flatMap edgeKeys)).eraseDups

def setDead (op : Op) (k : Key) : Option (Option Dead) :=
  match op with
  | .fresh dst _ => if k == dst then some none else none
  | .transfer src dst copy =>
    if k == {src with loc := dst} then some none
    else if !copy && k == src then some (some .moved) else none
  | .consume src => if k == src then some (some .moved) else none
  | .release _ dst => if dst.all (· == k) then some (some .uninit) else none
  | _ => none

/-- Each input fact generates its own output facts. Joining incoming edges is union. -/
def emit (ks : List Key) (op : Op) : Flag → List Flag
  | .reachable => .reachable :: ks.filterMap fun k =>
      (setDead op k).join.map (.dead k)
  | .dead k why => if (setDead op k).isSome then [] else [.dead k why]
  | _ => []

def refine (e : Edge) : Flag → List Flag
  | .reachable => .reachable :: e.empty.map (.dead · .moved)
  | .dead k why => if e.full == some k then [] else [.dead k why]
  | _ => []

def through (ks : List Key) (ops : List Op) (fs : List Flag) :=
  ops.foldl (fun acc op => acc.flatMap (emit ks op)) fs

/-- Only Linear roots have a live entry. All fields and array elements of such
    a root have the same owner. Spans do not affect the verdict. -/
abbrev Owners := Key → Option Loc

inductive Representation where
  | tokens | roots (owner : Owners)

def encode (rep : Representation) (f : Flag) : Flag :=
  match rep, f with
  | .roots owner, .held k => ((owner k).map Flag.live).getD .reachable
  | _, _ => f

abbrev Vertex := Nat × Flag

set_option wf.preprocess false in
/-- Each nonempty batch of consequences removes at least one unseen fact. -/
def saturate (step : List Vertex → List Vertex) (seen unseen : List Vertex) : List Vertex :=
  let out := step seen
  if _h : unseen.any (· ∈ out) then
    saturate step (unseen.filter (· ∈ out) ++ seen) (unseen.filter (· ∉ out))
  else seen
termination_by unseen.length
decreasing_by
  apply List.length_filter_lt_length_iff_exists.mpr
  simpa [out] using _h

def initial (ks : List Key) : List Flag := .reachable :: ks.map (.dead · .uninit)

def pool (g : Graph) (fs : List Flag) :=
  (List.range g.length).flatMap fun pc => fs.map (pc, ·)

def fixedPoint (step : List Vertex → List Vertex) (start domain : List Vertex) :=
  saturate step start (domain.filter (· ∉ start))

/-- Apply a block transfer on every outgoing edge. -/
def scatter (g : Graph) (pc : Nat) (transfer : Edge → List Flag) : List Vertex :=
  (g[pc]?.getD []).flatMap fun e => e.dest.toList.flatMap fun dst => (transfer e).map (dst, ·)

def moveStep (g : Graph) (ks : List Key) (vs : List Vertex) :=
  vs.flatMap fun (pc,f) => scatter g pc fun e => through ks e.ops (refine e f)

def movePool (g : Graph) (ks : List Key) :=
  pool g (.reachable :: ks.flatMap fun k => [.dead k .uninit, .dead k .moved])

def moves (g : Graph) (ks : List Key) :=
  fixedPoint (moveStep g ks) ((initial ks).map (0, ·)) (movePool g ks)

def mayAt (ks : List Key) (rep : Representation) (vs : List Vertex) (pc : Nat) :=
  ks.filter fun k => (pc,encode rep (.held k)) ∈ vs

def state (ks : List Key) (rep : Representation) (init vs : List Vertex) (pc : Nat) : Facts :=
  let dead := init.filterMap fun (i,f) => if i == pc then some f else none
  ⟨ks.filter (fun k => (deadAt dead k).isNone), mayAt ks rep vs pc⟩

def afterEdge (e : Edge) (may : List Key) :=
  e.ops.foldl (fun keys op => advance op keys) (may.filter (· ∉ e.empty))

def seeds (g : Graph) (ks : List Key) := (moves g ks).filter (·.2 == .reachable)

def residentStep (g : Graph) (ks : List Key) (rep : Representation) (start vs : List Vertex) :=
  start.flatMap fun (pc,_) => scatter g pc fun e =>
    (afterEdge e (mayAt ks rep vs pc)).map fun k => encode rep (.held k)

def residentPool (g : Graph) (ks : List Key) (rep : Representation) :=
  pool g (ks.map fun k => encode rep (.held k)).eraseDups

private def residentEntries (g : Graph) (ks : List Key) (rep : Representation)
    (start : List Vertex) :=
  fixedPoint (residentStep g ks rep start) start (residentPool g ks rep)

def residents (g : Graph) (ks : List Key) (rep : Representation) :=
  residentEntries g ks rep (seeds g ks)

/-- All facts at block entry, from the shared move analysis and the chosen ownership analysis. -/
def entries (g : Graph) (ks : List Key) (rep : Representation) :=
  (moves g ks ++ residents g ks rep).eraseDups

def assumeEdge (e : Edge) (s : Facts) : Facts :=
  ⟨e.full.toList ++ s.must.filter (· ∉ e.empty), s.may.filter (· ∉ e.empty)⟩

def execOps (ops : List Op) (w : World) := ops.foldl (fun s op => tick op s) w

def checkOps (r : Rules) (s : Facts) : List Op → Option Facts
  | [] => some s
  | op :: ops => if allowed r s op then
      checkOps r ⟨advance op s.must, advance op s.may⟩ ops else none

/-- Dropping any number of affine element slots succeeds even when other
    roots still have linear obligations. -/
theorem affine_rest_allowed (slots : List Key) (affine : ∀ k ∈ slots, k.token = false)
    (s : Facts) : ∃ t, checkOps {} s (slots.map (.release .dropRest <| some ·)) = some t := by
  induction slots generalizing s with
  | nil => exact ⟨_,rfl⟩
  | cons k ks ih =>
    have hk := affine k List.mem_cons_self
    have ok : allowed {} s (.release .dropRest (some k)) := by
      simp [allowed,reads,Rules.checkDrop]
      grind
    simpa only [List.map_cons,checkOps,ok,if_true] using
      ih (fun a ha => affine a (List.mem_cons_of_mem k ha)) _

def covers (a b : Facts) : Bool := b.must.all (· ∈ a.must) && a.may.all (· ∈ b.may)

def edgePost (g : Graph) (init : List Vertex) (s : Nat → Facts) (e : Edge) (t : Facts) :=
  match e.dest with
  | some dst => dst < g.length && (dst,.reachable) ∈ init && covers t (s dst)
  | none => e.abort || t.may.isEmpty

/-- Validate the entry seed and the outgoing certificate of each reachable block. -/
def valid (g : Graph) (init : List Vertex) (s : Nat → Facts) (r : Rules) :=
  decide ((0,.reachable) ∈ init ∧ (s 0).must = [] ∧
    ∀ pc ∈ List.range g.length, (pc,.reachable) ∈ init → ∀ e ∈ g[pc]?.getD [],
      (checkOps r (assumeEdge e (s pc)) e.ops).any (edgePost g init s e) = true)

private abbrev entryState (g : Graph) (ks : List Key) (rep : Representation) :=
  state ks rep (moves g ks) (residents g ks rep)

def accepts (g : Graph) (rep : Representation := .tokens) (r : Rules := {}) :=
  let ks := keys g
  let init := moves g ks
  let residents := residentEntries g ks rep (init.filter (·.2 == .reachable))
  valid g init (state ks rep init residents) r

def enabled (e : Edge) (w : World) :=
  e.empty.all (· ∉ mask w) && e.full.all (· ∈ mask w)

/-- Finite prefixes are observable even when a loop never exits. -/
inductive Path (g : Graph) : Nat → World → Flow → World → Prop
  | prefixAt : Path g pc w .running w
  | next (edge : e ∈ (g[pc]?).getD []) (guarded : enabled e w)
      (jump : e.dest = some dst) (tail : Path g dst (execOps e.ops w) f v) : Path g pc w f v
  | stop (edge : e ∈ (g[pc]?).getD []) (guarded : enabled e w)
      (endHere : e.dest = none) :
      Path g pc w (if e.abort then .aborted else .returned) (execOps e.ops w)

def explore (g : Graph) : Nat → Nat → World → List (Flow × World)
  | 0, _, w => [(.running,w)]
  | fuel+1, pc, w => ((g[pc]?).getD []).flatMap fun e =>
    if enabled e w then
      let v := execOps e.ops w
      match e.dest with
      | some dst => explore g fuel dst v
      | none => [(if e.abort then .aborted else .returned,v)]
    else []

inductive Command where
  | skip | stmt (body : Stmt)
  | seq (a b : Command) | branch (a b : Command)
  | loop (body : Command) | brk | cont | ret | abort
  | block (locals : List Ty) (body : Command)
  /-- Consume the source array, or a fresh array literal when omitted.
      The item binding is the next local. -/
  | forIn (linear : Bool) (length : Nat) (body : Command) (source : Option Place := none)

def arrayTy (linear : Bool) (length : Nat) : Ty :=
  .record (if linear then .linear else .affine) false length fun _ =>
    if linear then .token else .box

private structure Builder where
  blocks : Graph := []
  locals : Env := []
  linearRoots : List Loc := []

private abbrev Build := StateM Builder

private def addBlock (edges : List Edge) : Build Nat := do
  let pc := (← get).blocks.length + 1
  modify fun s => {s with blocks := edges :: s.blocks}
  return pc

/-- CFG locals keep distinct IDs when sibling scopes reuse a source index. -/
private def allocate (ts : List Ty) : Build Scope := do
  let start := (← get).locals.length
  let ids := List.range' start ts.length
  modify fun s => {s with locals := s.locals ++ ts, linearRoots :=
    ((ts.zip ids).filterMap fun (t,i) => if t.grade == .linear then some (localLoc i) else none)
      ++ s.linearRoots}
  return ids.zip ts

private def gotoEdge (dst : Nat) : Edge := {dest := some dst}
private def frameEnd : Edge := {ops := [.release .scopeEnd none]}

private def prepend (ops : List Op) (es : List Edge) :=
  es.map fun e => {e with ops := ops ++ e.ops}

private def exitGuards (env : Env) :=
  env.zipIdx.flatMap fun (t,i) => protect .scopeEnd t (localLoc i)

private structure Targets where
  brk : List Edge := [{ops := [.invalid]}]
  cont : List Edge := [{ops := [.invalid]}]
  ret : List Edge := [frameEnd]

private def iterLoc (serial : Nat) : Loc := ⟨true,⟨serial + 1,[]⟩⟩

private def compile (locals : Scope) (dest : Nat) (exit : Targets) : Command → Build Nat
  | .skip => addBlock [gotoEdge dest]
  | .stmt s => addBlock (prepend ((lower locals s).getD [.invalid]) [gotoEdge dest])
  | .brk => addBlock exit.brk
  | .cont => addBlock exit.cont
  | .ret => do addBlock (prepend (exitGuards (← get).locals) exit.ret)
  | .abort => addBlock [{abort := true}]
  | .seq a b => do
    let mid ← compile locals dest exit b
    compile locals mid exit a
  | .branch a b => do
    let yes ← compile locals dest exit a
    let no ← compile locals dest exit b
    addBlock [gotoEdge yes, gotoEdge no]
  | .block ts body => do
    if !ts.all Ty.formed then return ← addBlock [{ops := [.invalid]}]
    let ids ← allocate ts
    let drop := ids.flatMap fun (i,t) => release .scopeEnd t (localLoc i)
    let done ← addBlock (prepend drop [gotoEdge dest])
    compile (locals ++ ids) done
      {exit with brk := prepend drop exit.brk, cont := prepend drop exit.cont} body
  | .loop body => do
    let head ← addBlock []
    let enter ← compile locals head {exit with brk := [gotoEdge dest], cont := [gotoEdge head]} body
    modify fun s => {s with blocks := s.blocks.set (s.blocks.length - head) [gotoEdge enter]}
    return head
  | .forIn lin n body source => do
    let head ← addBlock []
    let iter := iterLoc head
    let header : Key := ⟨iter,false⟩
    -- Keep the static Next body edge even for a zero-length array.
    let slots := (List.range (max 1 n)).map fun i => (⟨iter.child i, lin⟩ : Key)
    let ty := if lin then Ty.token else Ty.box
    let id := (← get).locals.length
    let array := arrayTy lin n
    let intoIter := match source with
      | none => (array.keys iter).map (.fresh · 0)
      | some p => (do
        let (t,eval) ← evalExpr locals (.place p)
        guard (t.same array)
        return eval ++ transfer array scratch iter false).getD [.invalid]
    let ids ← allocate [ty]
    let item := localLoc id
    let dropItem := release .scopeEnd ty item
    let dropRest := (slots ++ [header]).map fun k => Op.release .dropRest (some k)
    let done ← addBlock (prepend dropRest [gotoEdge dest])
    let advance ← addBlock (prepend dropItem [gotoEdge head])
    if lin then modify fun s => {s with linearRoots := iter :: s.linearRoots}
    let enter ← compile (locals ++ ids) advance
      {brk := prepend dropItem [gotoEdge done], cont := [gotoEdge advance],
       ret := prepend dropRest exit.ret} body
    let more := slots.zipIdx.map fun (k,i) =>
      {empty := slots.take i, full := some k,
       ops := [.read [header], .release .overwrite (some ⟨item,lin⟩), .transfer k item false],
       dest := some enter : Edge}
    let exhausted : Edge := {
      empty := slots, ops := [.read [header], .release .scopeEnd (some header)], dest := some done }
    modify fun s => {s with blocks := s.blocks.set (s.blocks.length - head) (more ++ [exhausted])}
    addBlock (prepend intoIter [gotoEdge head])

def program (env : Env) (body : Command) : Graph × Owners := Id.run do
  let build : Build Nat := do
    let locals ← allocate env
    let done ← addBlock (prepend (exitGuards env) [frameEnd])
    compile locals done {} body
  let (entry,s) := build.run {}
  let owner := fun k : Key =>
    let root : Loc := {k.loc with place.path := []}
    -- The iterator header owns nothing itself: it stays live exactly while an element may remain.
    if root.temp && root != scratch && k.loc.place.path.isEmpty && !k.token then none
    else if root == scratch || root ∈ s.linearRoots then some root else none
  let start := if env.all Ty.formed then [gotoEdge entry] else [{ops := [.invalid]}]
  return (start :: s.blocks.reverse, owner)

/-- A finite derivation can use any finite set of earlier entry facts as premises. -/
inductive Arrives (step : List Vertex → List Vertex) (seed domain : List Vertex) : Vertex → Prop
  | start (h : v ∈ seed) : Arrives step seed domain v
  | inferFrom (vs : List Vertex) (prev : ∀ a ∈ vs, Arrives step seed domain a)
      (out : v ∈ step vs) (inside : v ∈ domain) : Arrives step seed domain v

private abbrev MonotoneStep (step : List Vertex → List Vertex) :=
  ∀ {xs ys : List Vertex}, xs ⊆ ys → step xs ⊆ step ys

private theorem saturate_spec (mono : MonotoneStep step) (seen unseen : List Vertex)
    (init : seed ⊆ seen) (sound : ∀ v ∈ seen, Arrives step seed domain v)
    (left : ∀ v, v ∈ unseen ↔ v ∈ domain ∧ v ∉ seen) (v : Vertex) :
    v ∈ saturate step seen unseen ↔ Arrives step seed domain v := by
  induction seen, unseen using saturate.induct step with
  | case1 seen unseen out hit ih =>
    rw [saturate, dif_pos hit]
    apply ih
    · grind [List.Subset]
    · intro a ha
      rcases List.mem_append.mp ha with h | h
      · obtain ⟨hu,ho⟩ := List.mem_filter.mp h
        exact .inferFrom seen sound (of_decide_eq_true ho) ((left a).mp hu).1
      · exact sound _ h
    · simp [left]; grind
  | case2 seen unseen out stop =>
    rw [saturate, dif_neg stop]
    refine ⟨sound v,fun h => ?_⟩
    induction h with
    | start hs => exact init hs
    | inferFrom vs _ out hd ih =>
      have hit := mono (show vs ⊆ seen from fun _ => ih _) out
      grind

private theorem fixedPoint_spec (mono : MonotoneStep step) (start domain : List Vertex)
    (v : Vertex) :
    v ∈ fixedPoint step start domain ↔ Arrives step start domain v :=
  saturate_spec mono _ _ (List.Subset.refl _) (fun _ => .start) (by simp) v

private theorem checkOps_post (ops : List Op) (h : checkOps {fieldMove := b} s ops = some t)
    (models : Models s w) (inv : Inv w) : Models t (execOps ops w) ∧ Inv (execOps ops w) := by
  induction ops generalizing s w with
  | nil => cases h; exact ⟨models,inv⟩
  | cons op ops ih =>
    simp only [checkOps] at h
    split at h
    · exact ih h (models_tick op models) (inv_tick (b := b) (by assumption) models inv)
    · contradiction

private theorem assume_models (s : Facts) (w : World) (e : Edge)
    (hw : Models s w) (he : enabled e w) : Models (assumeEdge e s) w := by
  obtain ⟨must,may⟩ := hw
  cases full : e.full <;> simp_all [enabled, Models, assumeEdge] <;> grind

private theorem covers_models (h : covers a b) (hw : Models a w) : Models b w := by
  simp only [covers,Bool.and_eq_true,List.all_eq_true,decide_eq_true_eq] at h
  exact ⟨fun _ hk => hw.1 (h.1 _ hk), fun _ hk => h.2 _ (hw.2 hk)⟩

private theorem valid_spec {g : Graph} {init s r} : valid g init s r = true ↔
    (0,.reachable) ∈ init ∧ (s 0).must = [] ∧
    ∀ pc < g.length, (pc,.reachable) ∈ init → ∀ e ∈ g[pc]?.getD [],
      ∃ t, checkOps r (assumeEdge e (s pc)) e.ops = some t ∧ edgePost g init s e t := by
  simp [valid, Option.any_eq_true]

private theorem pc_bound {g : Graph} (edge : e ∈ g[pc]?.getD []) : pc < g.length := by
  apply Classical.byContradiction
  intro h
  simp [List.getElem?_eq_none (by omega : g.length ≤ pc)] at edge

private theorem path_post (h : valid g vs s {fieldMove := b}) (p : Path g pc w f v)
    (hr : (pc,.reachable) ∈ vs) (hm : Models (s pc) w)
    (hi : Inv w) : Inv v ∧ (f = .returned → v.heap = []) := by
  induction p with
  | prefixAt => exact ⟨hi,by simp⟩
  | next edge guarded jump _ ih =>
    obtain ⟨t,ht,hd⟩ := (valid_spec.mp h).2.2 _ (pc_bound edge) hr _ edge
    simp only [edgePost,jump,Bool.and_eq_true,decide_eq_true_eq,and_assoc] at hd
    obtain ⟨mt,it⟩ := checkOps_post _ ht (assume_models _ _ _ hm guarded) hi
    exact ih hd.2.1 (covers_models hd.2.2 mt) it
  | stop edge guarded endHere =>
    obtain ⟨t,ht,hd⟩ := (valid_spec.mp h).2.2 _ (pc_bound edge) hr _ edge
    simp only [edgePost,endHere,Bool.or_eq_true,List.isEmpty_iff] at hd
    obtain ⟨mt,it⟩ := checkOps_post _ ht (assume_models _ _ _ hm guarded) hi
    refine ⟨it, fun ret => ?_⟩
    rcases hd with ha | empty
    · simp [ha] at ret
    · have sub := mt.2
      rw [empty] at sub
      simpa [mask] using List.eq_nil_of_subset_nil sub

/-- No allocation bound and no loop fuel. The running case includes every
    finite prefix of a nonterminating execution. -/
theorem token_sound (fieldMove : Bool) (g : Graph) (rep : Representation)
    (ok : accepts g rep {fieldMove})
    (p : Path g 0 {} f w) :
    w.badRead = false ∧ ∀ i < w.next,
      countToken i w.dropped = 0 ∧ (f = .returned → countToken i w.consumed = 1) ∧
      countToken i w.consumed ≤ 1 := by
  change valid g (moves g (keys g)) (entryState g (keys g) rep) _ = true at ok
  have h := valid_spec.mp ok
  have hw : Models (entryState g (keys g) rep 0) {} := by
    constructor <;> simp [h.2.1,mask]
  have hi : Inv {} := ⟨rfl,fun _ => rfl, fun _ => by simp [countToken]⟩
  obtain ⟨inv,ret⟩ := path_post ok p h.1 hw hi
  refine ⟨inv.readOk, fun i lt => ?_⟩
  have hb := inv.balance i
  rw [if_pos lt] at hb
  exact ⟨inv.noDrop i, fun hf => by simpa [ret hf,countToken] using hb, by omega⟩

theorem linear_sound (g : Graph) (rep : Representation) (ok : accepts g rep)
    (p : Path g 0 {} f w) :
    w.badRead = false ∧ ∀ i < w.next, countToken i w.dropped = 0 ∧
      (f = .returned → countToken i w.consumed = 1) ∧ countToken i w.consumed ≤ 1 :=
  token_sound true g rep ok p

private theorem mem_residentPool {g : Graph} {ks rep pc f} :
    (pc,f) ∈ residentPool g ks rep ↔ pc < g.length ∧ ∃ k ∈ ks, encode rep (.held k) = f := by
  simp [residentPool,pool]

private theorem mem_step {g : Graph} {ks rep vs dst f} :
    (dst,f) ∈ residentStep g ks rep (seeds g ks) vs ↔ ∃ pc, (pc,.reachable) ∈ moves g ks ∧
      ∃ e ∈ g[pc]?.getD [], e.dest = some dst ∧
        ∃ k ∈ afterEdge e (mayAt ks rep vs pc), encode rep (.held k) = f := by
  simp [residentStep,scatter,seeds]
  grind

private theorem after_mono (e : Edge) (sub : xs ⊆ ys) : afterEdge e xs ⊆ afterEdge e ys := by
  apply List.foldl_rel (r := List.Subset) _ (fun op _ _ _ h => advance_mono op h)
  grind [List.Subset]

private theorem may_subset {ks rep rep' xs ys pc}
    (h : ∀ k ∈ ks, (pc,encode rep (.held k)) ∈ xs → (pc,encode rep' (.held k)) ∈ ys) :
    mayAt ks rep xs pc ⊆ mayAt ks rep' ys pc := by
  intro k hk
  simpa [mayAt] using (List.mem_filter.mp hk).imp_right
    (fun hv => decide_eq_true (h k (List.mem_filter.mp hk).1 (of_decide_eq_true hv)))

private theorem step_mono (g : Graph) (ks : List Key) (rep : Representation) :
    MonotoneStep (residentStep g ks rep (seeds g ks)) := by
  intro xs ys sub ⟨dst,f⟩ h
  obtain ⟨pc,hr,e,he,j,k,hk,rfl⟩ := mem_step.mp h
  apply mem_step.mpr ⟨pc,hr,e,he,j,k,after_mono e ?_ hk,rfl⟩
  exact may_subset (fun _ _ hv => sub hv)

private theorem residents_fixedPoint {g ks rep v} : v ∈ residents g ks rep ↔
      Arrives (residentStep g ks rep (seeds g ks)) (seeds g ks) (residentPool g ks rep) v :=
  fixedPoint_spec (step := residentStep g ks rep (seeds g ks)) (step_mono g ks rep) _ _ _

theorem moves_fixedPoint (g : Graph) (ks : List Key) (v : Vertex) :
    v ∈ moves g ks ↔ Arrives (moveStep g ks) ((initial ks).map (0, ·)) (movePool g ks) v := by
  apply fixedPoint_spec
  intro xs ys h v hv
  obtain ⟨a,ha,hv⟩ := List.mem_flatMap.mp hv
  exact List.mem_flatMap.mpr ⟨a,h ha,hv⟩

theorem entries_fixedPoint (g : Graph) (ks : List Key) (rep : Representation) (v : Vertex) :
    v ∈ entries g ks rep ↔
      Arrives (moveStep g ks) ((initial ks).map (0, ·)) (movePool g ks) v ∨
      Arrives (residentStep g ks rep (seeds g ks)) (seeds g ks) (residentPool g ks rep) v := by
  simp only [entries, List.mem_eraseDups, List.mem_append, moves_fixedPoint, residents_fixedPoint]

private theorem move_flag {g ks pc f} (h : (pc,f) ∈ moves g ks) :
    f = .reachable ∨ ∃ k why, f = .dead k why := by
  cases (moves_fixedPoint ..).mp h with
  | start hs => simp [initial] at hs; grind
  | inferFrom _ _ _ hp => simp [movePool, pool] at hp; grind

theorem roots_no_held_entries (g : Graph) (ks : List Key) (owner : Owners) (pc : Nat) (k : Key) :
    (pc,.held k) ∉ entries g ks (.roots owner) := by
  intro h
  rcases List.mem_append.mp (List.mem_eraseDups.mp h) with hm | h
  · grind [move_flag]
  cases residents_fixedPoint.mp h with
  | start hs => simp [seeds] at hs
  | inferFrom _ _ _ hp =>
    obtain ⟨_,a,_,eq⟩ := mem_residentPool.mp hp
    cases h : owner a <;> simp_all [encode]

private theorem Arrives.simulate (P : Vertex → Prop) (start : ∀ v ∈ seed, P v)
    (stepP : ∀ vs, (∀ v ∈ vs, P v) → ∀ v ∈ step vs, v ∈ domain → P v)
    (h : Arrives step seed domain v) : P v := by
  induction h with
  | start hs => exact start _ hs
  | inferFrom vs _ out inside ih => exact stepP vs ih _ out inside

private theorem entry_closed (hr : (pc,.reachable) ∈ moves g ks) (he : e ∈ g[pc]?.getD [])
    (hd : e.dest = some dst) (bound : dst < g.length) (hk : k ∈ ks)
    (out : k ∈ afterEdge e (entryState g ks rep pc).may) :
    (dst,encode rep (.held k)) ∈ residents g ks rep :=
  residents_fixedPoint.mpr (.inferFrom _ (fun _ h => residents_fixedPoint.mp h)
    (mem_step.mpr ⟨pc,hr,e,he,hd,k,out,rfl⟩) (mem_residentPool.mpr ⟨bound,k,hk,rfl⟩))

private theorem project_forward (g : Graph) (ks : List Key) (rep : Representation) (v : Vertex)
    (h : v ∈ residents g ks .tokens) : (v.1,encode rep v.2) ∈ residents g ks rep := by
  apply Arrives.simulate (fun v => (v.1,encode rep v.2) ∈ residents g ks rep)
    _ _ (residents_fixedPoint.mp h)
  · rintro ⟨pc,f⟩ hf
    obtain ⟨hin,eq⟩ := List.mem_filter.mp hf
    have eq : f = .reachable := beq_iff_eq.mp eq
    subst f
    apply residents_fixedPoint.mpr (.start ?_)
    cases rep <;> simpa [seeds,encode] using hin
  · rintro vs ih ⟨dst,f⟩ out inside
    obtain ⟨bound,k,hk,rfl⟩ := mem_residentPool.mp inside
    obtain ⟨pc,hr,e,he,j,a,ha,eq⟩ := mem_step.mp out
    cases Flag.held.inj eq
    apply entry_closed hr he j bound hk (after_mono e ?_ ha)
    exact may_subset (fun _ _ hv => ih _ hv)

/-- At block entry a guard on a whole linear value is exactly Rust's
    membership test on its root, including nominal records without token leaves. -/
theorem root_guard_iff (g : Graph) (ks : List Key) (owner : Owners) (pc : Nat)
    (whole : List Key) (member : witness ∈ whole)
    (layout : ∀ k ∈ whole, k ∈ ks ∧ owner k = some root) (why : Reason) :
    allowed {} (entryState g ks (.roots owner) pc) (.protect why whole) = true ↔
      (pc,.live root) ∉ entries g ks (.roots owner) := by
  have absent : (pc,.live root) ∉ moves g ks := by grind [move_flag]
  simp only [entries, List.mem_eraseDups, List.mem_append, absent, false_or]
  have guard : Rules.checkDrop {} why = true := by cases why <;> rfl
  simp [entryState, state, mayAt, allowed, reads, guard, List.all_eq_false]
  grind [encode]

private theorem moreMay (g : Graph) (ks : List Key) (rep : Representation) (pc : Nat) :
    (entryState g ks .tokens pc).may ⊆ (entryState g ks rep pc).may :=
  may_subset (fun _ _ => project_forward g ks rep _)

private theorem allowed_mono {a b : Facts} (hm : a.must = b.must) (hy : a.may ⊆ b.may)
    (h : allowed r b op) : allowed r a op := by
  cases op <;> simp_all [allowed,List.all_eq_true]
  all_goals grind

private theorem checkOps_mono (ops : List Op) {a b t : Facts}
    (hm : a.must = b.must) (hy : a.may ⊆ b.may) (h : checkOps r b ops = some t) :
    ∃ u, checkOps r a ops = some u ∧ u.must = t.must ∧ u.may ⊆ t.may := by
  induction ops generalizing a b with
  | nil => cases h; exact ⟨_,rfl,hm,hy⟩
  | cons op ops ih =>
    simp only [checkOps] at h ⊢
    split at h
    next hb =>
      rw [if_pos (allowed_mono hm hy hb)]
      apply ih _ _ h
      · simp [hm]
      · exact advance_mono op hy
    next => contradiction

private theorem checked_may (ops : List Op) (ok : checkOps r s ops = some t) :
    t.may = ops.foldl (fun ks op => advance op ks) s.may := by
  induction ops generalizing s with
  | nil => cases ok; rfl
  | cons op ops ih =>
    simp only [checkOps] at ok
    split at ok <;> first | exact ih ok | contradiction

/-- Erasing field locations to their linear root can only introduce rejections. -/
theorem roots_conservative (g : Graph) (owner : Owners) (ok : accepts g (.roots owner)) :
    accepts g .tokens := by
  let ks := keys g
  obtain ⟨reach,empty,checked⟩ := valid_spec.mp ok
  apply valid_spec.mpr
  refine ⟨reach,empty,?_⟩
  intro pc bound hr e edge
  obtain ⟨t,ht,post⟩ := checked pc bound hr e edge
  have sub := moreMay g ks (.roots owner) pc
  obtain ⟨u,hu,mu,yu⟩ := checkOps_mono (a := assumeEdge e (entryState g ks .tokens pc))
    (b := assumeEdge e (entryState g ks (.roots owner) pc)) e.ops
    rfl (by intro k hk; exact List.mem_filter.mpr ⟨sub (List.mem_filter.mp hk).1,
      (List.mem_filter.mp hk).2⟩) ht
  refine ⟨u,hu,?_⟩
  cases j : e.dest with
  | none =>
    simp only [edgePost, j, Bool.or_eq_true, List.isEmpty_iff] at post ⊢
    rcases post with abort | empty
    · exact Or.inl abort
    · exact Or.inr (List.eq_nil_of_subset_nil (empty ▸ yu : u.may ⊆ []))
  | some dst =>
    simp only [edgePost, j, Bool.and_eq_true, decide_eq_true_eq, and_assoc] at post ⊢
    obtain ⟨bound,reachable,cover⟩ := post
    simp only [covers,Bool.and_eq_true,List.all_eq_true,decide_eq_true_eq] at cover ⊢
    refine ⟨bound,reachable,fun k hk => mu.symm ▸ cover.1 k hk,fun k hk => ?_⟩
    have root := cover.2 k (yu hk)
    have inside := (List.mem_filter.mp root).1
    exact List.mem_filter.mpr ⟨inside,decide_eq_true (entry_closed hr edge j bound inside
      (by simpa only [checked_may _ hu] using hk))⟩

theorem explore_path (fuel : Nat) {g : Graph} (h : (f,v) ∈ explore g fuel pc w) :
    Path g pc w f v := by
  induction fuel generalizing pc w f v with
  | zero =>
    obtain ⟨rfl,rfl⟩ := by simpa [explore] using h
    exact .prefixAt
  | succ n ih =>
    obtain ⟨e,he,h⟩ := List.mem_flatMap.mp h
    split at h
    next guard =>
      cases j : e.dest with
      | none =>
        obtain ⟨rfl,rfl⟩ := by simpa [j] using h
        exact .stop he guard j
      | some dst => exact .next he guard j (ih (by simpa [j] using h))
    next => contradiction

end Mutual.Linear.CFG
