/-! Call footprints, view-relative refill obligations, and concrete loan and storage traces. -/

namespace Mutual

inductive Mode where
  | R | W
  deriving DecidableEq, Repr

def Mode.le : Mode → Mode → Bool
  | .W, .R => false
  | _, _ => true

def Mode.clash : Mode → Mode → Bool
  | .R, .R => false
  | _, _ => true

abbrev Path := List Nat

def overlap (p q : Path) : Bool := p.isPrefixOf q || q.isPrefixOf p

structure SlotAccess (α : Type) where
  slot : Nat
  path : Path
  mode : α
  deriving DecidableEq, Repr

abbrev Acc := SlotAccess Mode

inductive BodyOp
  | R | W | move | linearStore
  deriving DecidableEq, Repr

abbrev BodyAcc := SlotAccess BodyOp

def BodyAcc.effect (a : BodyAcc) : Acc :=
  ⟨a.slot, a.path, match a.mode with | .R => .R | .W | .move | .linearStore => .W⟩

/-! Moves and stores through a stable view binding. The checker names holes
    relative to that binding. The machine names uninitialized storage absolutely. -/

abbrev Hole := Nat × Path

def BodyAcc.key (a : BodyAcc) : Hole := (a.slot, a.path)

def BodyOp.store : BodyOp → Bool
  | .W | .linearStore => true
  | _ => false

def address (resolve : Nat → Path) (h : Hole) := resolve h.1 ++ h.2

def fills (dst h : Hole) := dst.1 == h.1 && dst.2.isPrefixOf h.2

def mayAlias (origins : Nat → List Path) (a h : Hole) :=
  if a.1 == h.1 then overlap a.2 h.2 else
    (origins a.1).any fun p => (origins h.1).any fun q => overlap (p ++ a.2) (q ++ h.2)

structure Holes where
  may : List Hole := []
  definite : List Hole := []
  deriving Repr

def Holes.join (l r : Holes) : Holes :=
  ⟨l.may ++ r.may, l.definite.filter r.definite.contains⟩

/-- Relative holes and absolute storage have the same move and refill transfer. -/
def BodyOp.update (op : BodyOp) (key : α) (fill : α → Bool) (xs : List α) :=
  if op == .move then key :: xs else if op.store then xs.filter (!fill ·) else xs

def Holes.step (hs : Holes) (a : BodyAcc) : Holes :=
  let update := a.mode.update a.key (fills a.key)
  ⟨update hs.may, update hs.definite⟩

/-- At each instruction the exclusive loan protects its possible origins until
    last use. A normal return checks every hole, even in the weakened checker. -/
def checkRefills (origins : Nat → List Path) (normal checkDeath : Bool) (hs : Holes) :
    List BodyAcc → Bool
  | [] => !(normal || checkDeath) || hs.may.isEmpty
  | a :: rest =>
    let live := fun (h : Hole) => (a :: rest).any (fun b => b.slot == h.1)
    hs.may.all (fun h => (!checkDeath || live h) &&
      (!(live h && mayAlias origins a.key h) || (a.mode.store && fills a.key h))) &&
    (a.mode != .linearStore || hs.definite.contains a.key) &&
    checkRefills origins normal checkDeath (hs.step a) rest

def clearAt (moved : List Path) (p : Path) := !moved.any (overlap p)
def storeOk (moved : List Path) (p : Path) :=
  !moved.any (fun q => q != p && q.isPrefixOf p)

def storageGuard (strict : Bool) (op : BodyOp) (dead : List Path) (dst : Path) :=
  if op.store then !strict || storeOk dead dst else clearAt dead dst

/-- On concrete storage a read or move can fault. The inline initialization
    analysis runs the same transfers on may-moves and also checks projections
    on a store: a field store cannot revive a wholly moved parent. -/
def walkStorage (checkStore : Bool) (resolve : Nat → Path) (dead : List Path) :
    List BodyAcc → Option (List Path)
  | [] => some dead
  | a :: rest =>
    let dst := address resolve a.key
    if storageGuard checkStore a.mode dead dst then
       walkStorage checkStore resolve (a.mode.update dst dst.isPrefixOf dead) rest else none

def execBody := walkStorage false

def readsUninit (resolve : Nat → Path) (dead : List Path) (body : List BodyAcc) :=
  (execBody resolve dead body).isNone

inductive Arg where
  | place (p : Path) | view (v : Nat)
  deriving DecidableEq, Repr

inductive ViewId
  | caller (id : Nat)
  | component (index : Nat)
  deriving DecidableEq, Repr

inductive Stmt
  | access (p : Path) (m : Mode)
  | borrow (v : Nat) (p : Path) (m : Mode)
  | move (p : Path) | use (v : ViewId) (path : Path := [])
  deriving DecidableEq, Repr

def Stmt.readResult (i : Nat) (path : Path) := Stmt.use (.component i) path

/-- Terminal shared-view expressions. A choice has either origin at runtime.
    Forming a view does not contribute an access to the footprint. -/
inductive ReturnView
  | slot (s : Nat)
  | field (view : ReturnView) (field : Nat)
  | choice (left right : ReturnView)
  deriving Repr

def ReturnView.origins : ReturnView → List (Nat × Path)
  | .slot s => [(s, [])]
  | .field v i => v.origins.map fun (s,p) => (s, p ++ [i])
  | .choice l r => l.origins ++ r.origins

def summarizeRet (returns : List ReturnView) := returns.map fun v => v.origins.eraseDups

structure Prog where
  pre : List Stmt
  body : List BodyAcc
  args : List Arg
  post : List Stmt
  moved : List Path := []  -- possibly moved after pre, before argument evaluation
  returns : List ReturnView := []
  deriving Repr

def Prog.effects (pg : Prog) : List Acc := pg.body.map BodyAcc.effect

inductive Tag
  | user (v : ViewId) (parent : Option Nat := none)
  | tmp (s : Nat) (parent : Option Nat)
  deriving DecidableEq, Repr

inductive Ev
  | create (t : Tag) (p : Path) (m : Mode)
  | acc (via : Option Tag) (p : Path) (m : Mode)
  | touch (t : Tag)
  deriving DecidableEq, Repr

/-- A reborrow acts through its parent, but only its own slot owns the temporary. -/
def actsFor (via : Option Tag) : Tag → Bool
  | t@(.user v _) => via == some t || match via with
    | some (.tmp _ parent) | some (.user _ parent) => parent.map ViewId.caller == some v
    | none => false
  | t@(.tmp ..) => via == some t

def Ev.isUseOf (t : Tag) : Ev → Bool
  | .acc via _ _ => actsFor via t
  | .create (.user _ (some v)) _ _ => t == .user (.caller v)
  | .touch t' => t' == t
  | _ => false

/-- Acting for a caller view also requires permission for the access mode.
    Temporary tags identify slots, which can have several independent footprint loans. -/
def authorized (via : Option Tag) (t : Tag) (access loan : Mode) : Bool :=
  actsFor via t && match t with
    | .user .. => access.le loan
    | .tmp .. => true

def Ev.hits (t : Tag) (p : Path) (m : Mode) : Ev → Bool
  | .create t' q m' => !authorized (some t') t m' m && overlap p q && m.clash m'
  | .acc via q m' => !authorized via t m' m && overlap p q && m.clash m'
  | .touch _ => false

def loanBroken (t : Tag) (p : Path) (m : Mode) : List Ev → Bool
  | [] => false
  | e :: rest => (e.hits t p m && rest.any (·.isUseOf t)) || loanBroken t p m rest

def violates : List Ev → Bool
  | [] => false
  | e :: rest =>
    (match e with
     | .create t p m => loanBroken t p m rest
     | _ => false) || violates rest

def declaredAfter (checkCaller : Bool) (components : Nat) : List Nat → List Stmt → Option (List Nat)
  | seen, [] => some seen
  | seen, .borrow v _ _ :: rest =>
    if checkCaller && seen.contains v then none else declaredAfter checkCaller components (v :: seen) rest
  | seen, .use v _ :: rest =>
    let bound := match v with
      | .caller w => !checkCaller || seen.contains w
      | .component i => decide (i < components)
    if bound then declaredAfter checkCaller components seen rest else none
  | seen, _ :: rest => declaredAfter checkCaller components seen rest

variable (pg : Prog)

def validSlot (s : Nat) : Bool := s < pg.args.length

def originOf (v : Nat) : Path × Mode :=
  ((pg.pre ++ pg.post).findSome? fun
    | .borrow w p m => if w = v then some (p, m) else none
    | _ => none).getD ([], .R)

def parent (s : Nat) : Option Nat :=
  match pg.args[s]? with
  | some (.view v) => some v
  | _ => none

def slotTag (s : Nat) := Tag.tmp s (parent pg s)

def viaOf (viaTmp : Bool) (s : Nat) : Option Tag :=
  if viaTmp then some (slotTag pg s) else (parent pg s).map fun v => Tag.user (.caller v)

def base (s : Nat) : Path :=
  match pg.args[s]? with
  | some (.place q) => q
  | some (.view v) => (originOf pg v).1
  | none => []

abbrev ResultPlace := Option Nat × Path

def location (a : SlotAccess α) : Path := base pg a.slot ++ a.path

def retPlace (origin : Nat × Path) : ResultPlace :=
  (parent pg origin.1, location pg (⟨origin.1, origin.2, .R⟩ : Acc))

def resultPlaces := (summarizeRet pg.returns).map fun xs => (xs.map (retPlace pg)).eraseDups

structure ViewBinding where
  origins : List ResultPlace
  mode : Mode

def viewBinding (places : List (List ResultPlace)) : ViewId → ViewBinding
  | .caller v =>
    let (p,m) := originOf pg v
    ⟨[(none,p)], m⟩
  | .component i => ⟨places[i]?.getD [], .R⟩

def viewLoans (v : ViewId) (binding : ViewBinding) :=
  binding.origins.map fun (parent,p) => Ev.create (.user v parent) p binding.mode

def stmtEvs (places : List (List ResultPlace)) : Stmt → List Ev
  | .access p m => [.acc none p m]
  | .borrow v p m => viewLoans (.caller v) ⟨[(none,p)], m⟩
  | .move p => [.acc none p .W]
  | .use v path =>
    let binding := viewBinding pg places v
    binding.origins.map fun (parent,p) => .acc (some (.user v parent)) (p ++ path) binding.mode

/-- Verify the definition once on formal parameter roots. The call's
    footprint loans justify treating different formal slots as disjoint. -/
def bodyOk :=
  (pg.returns.all fun v => v.origins.all (validSlot pg ·.1)) && pg.body.all (validSlot pg ·.slot) &&
    checkRefills (fun s => [[s]]) true true {} pg.body

/-- Caller declarations are checked by wellFormed. Both verdicts check component scope. -/
def scopeOk (checkCaller : Bool) : Bool :=
  match declaredAfter checkCaller 0 [] pg.pre with
  | none => false
  | some seen =>
    (!checkCaller || pg.args.all fun | .view v => seen.contains v | .place _ => true) &&
    (declaredAfter checkCaller pg.returns.length seen pg.post).isSome

def wellFormed := scopeOk pg true && bodyOk pg

def accEv (viaTmp : Bool) (a : Acc) := Ev.acc (viaOf pg viaTmp a.slot) (location pg a) a.mode

def createOf (a : Acc) := Ev.create (slotTag pg a.slot) (location pg a) a.mode

def createEvs (as : List Acc) := (as.filter (validSlot pg ·.slot)).map (createOf pg)

def touchTmps : List Ev :=
  (List.range pg.args.length).map fun s => .touch (slotTag pg s)

def touchViews : List Ev :=
  pg.args.filterMap fun | .view v => some (.touch (.user (.caller v))) | _ => none

def resultLoans (places : List (List ResultPlace)) :=
  (places.mapIdx fun i origins =>
    viewLoans (.component i) ⟨origins, .R⟩).flatten

def continuation (loans : List (List ResultPlace)) (reads := loans) :=
  resultLoans loans ++ pg.post.flatMap (stmtEvs pg reads)

def wrapAt (loans reads : List (List ResultPlace)) (mid : List Ev) : List Ev :=
  pg.pre.flatMap (stmtEvs pg []) ++ mid ++ continuation pg loans reads

def wrap := wrapAt pg (resultPlaces pg) (resultPlaces pg)

def inlineEvs (a : Acc) : List Ev :=
  accEv pg false a :: ((parent pg a.slot).map fun v => Ev.touch (.user (.caller v))).toList

def inlineTrace : List Ev :=
  wrap pg (pg.effects.flatMap (inlineEvs pg))

def runtimeMid (as : List Acc) :=
  createEvs pg as ++ as.map (accEv pg true) ++ touchTmps pg

def sumMid (as : List Acc) := runtimeMid pg as ++ touchViews pg

/-- Each component keeps its chosen origin through the continuation. -/
def runtimeTrace (pick : List ResultPlace) :=
  let chosen := pick.map ([·])
  wrapAt pg chosen chosen (runtimeMid pg pg.effects)

def OriginChoice (pick : List ResultPlace) : Prop :=
  pick.length = pg.returns.length ∧ ∀ i (h : i < pick.length),
    pick[i] ∈ (resultPlaces pg)[i]?.getD []

def summaryTrace (sum : List Acc) := wrap pg (sumMid pg sum)

/-- Preserve first-path order while choosing the strongest mode at each path. -/
def joined (xs : List Acc) := (xs.map fun a =>
  let write := {a with mode := Mode.W}
  if write ∈ xs then write else a).eraseDups

def properCover (a e : Acc) :=
  a.slot == e.slot && a.path != e.path && a.path.isPrefixOf e.path && e.mode.le a.mode

def compact (xs : List Acc) :=
  let j := joined xs
  j.filter fun e => !j.any (properCover · e)

def summarize (body : List BodyAcc) : List Acc := compact (body.map BodyAcc.effect)

/-- Evaluate all argument expressions before createEvs forms the call loans. -/
inductive ArgStep where
  | mutArg (slot : Nat)  -- identifies an exclusive argument without accessing its place
  | owner (p : Path) (m : Mode)
  | move (p : Path)
  deriving Repr

def mutArgsWf (steps : List ArgStep) := steps.all fun
  | .mutArg s => validSlot pg s && (parent pg s).all (fun v => (originOf pg v).2 == .W)
  | _ => true

def ArgStep.stmt : ArgStep → Option Stmt
  | .mutArg _ => none
  | .owner p m => some (.access p m)
  | .move p => some (.move p)

def argStorage (steps : List ArgStep) := steps.filterMap ArgStep.stmt

def evaluated : List ArgStep → Prog
  | [] => pg
  | st :: rest => { pg with pre := pg.pre ++ argStorage (st :: rest) }

def entryOk (sum : List Acc) := sum.all fun a => clearAt pg.moved (location pg a)

def Stmt.storage (places : List (List ResultPlace)) : Stmt → List BodyAcc
  | .access p m => [⟨0,p,if m == .W then .W else .R⟩]
  | .move p => [⟨0,p,.move⟩]
  | .borrow _ p _ => [⟨0,p,.R⟩]
  | .use v path => (viewBinding pg places v).origins.map fun (_,p) => ⟨0,p ++ path,.R⟩

def checkStorage (places : List (List ResultPlace)) (moved : List Path) (stmts : List Stmt) :=
  walkStorage true (fun _ => []) moved (stmts.flatMap (Stmt.storage pg places))

def continuationStorage (places : List (List ResultPlace)) :=
  (places.flatten.map fun (_,p) => (⟨0,p,.R⟩ : BodyAcc)) ++ pg.post.flatMap (Stmt.storage pg places)

/-- Execute the extracted block and its continuation with the same storage rules. -/
def region (strict : Bool) (pg : Prog) (dead : List Path) :=
  (walkStorage strict (base pg) dead pg.body).bind fun after =>
    walkStorage strict (fun _ => []) after (continuationStorage pg (resultPlaces pg))

def readsUninitAt (run : Prog) (args : List BodyAcc) (dead : List Path) :=
  ((execBody (fun _ => []) dead args).bind (region false run)).isNone

def executionReadsUninit (dead : List Path) (steps : List ArgStep := []) :=
  readsUninitAt (evaluated pg steps) ((argStorage steps).flatMap (Stmt.storage pg [])) dead

def noStoreMoved := pg.body.all fun a =>
  !a.mode.store || clearAt pg.moved (location pg a)

def inlineOk :=
  (scopeOk pg false && bodyOk pg) && (region true pg pg.moved).isSome && !violates (inlineTrace pg)

def runtimeOk (pick : List ResultPlace) (steps : List ArgStep := []) :=
  !violates (runtimeTrace (evaluated pg steps) pick)

def checkedCall :=
  (scopeOk pg false && bodyOk pg) && entryOk pg (summarize pg.body) &&
    (walkStorage true (fun _ => []) pg.moved (continuationStorage pg (resultPlaces pg))).isSome &&
    !violates (summaryTrace pg (summarize pg.body))

def stagedVerdict (run : Prog) (wf : Bool) (after : Option (List Path)) :=
  wf && after.any fun moved => checkedCall {run with moved}

def callOk (steps : List ArgStep := []) :=
  stagedVerdict (evaluated pg steps) (mutArgsWf pg steps) (checkStorage pg [] pg.moved (argStorage steps))

def moveAsRead (a : BodyAcc) : Acc :=
  if a.mode == .move then ⟨a.slot, a.path, .R⟩ else a.effect

def moveAtRoot (a : BodyAcc) : Acc :=
  if a.mode == .move then ⟨a.slot, [], .W⟩ else a.effect

def callWithEffect (effect : BodyAcc → Acc) : Bool :=
  !violates (summaryTrace pg (compact (pg.body.map effect)))

def viewArgsLiveOut : Bool :=
  pg.args.all fun
    | .view v => (pg.post.flatMap (stmtEvs pg (resultPlaces pg))).any (·.isUseOf (.user (.caller v)))
    | _ => true

def slotsDisjoint : Bool :=
  pg.effects.all fun a => pg.effects.all fun b =>
    a.slot == b.slot ||
      !(overlap (location pg a) (location pg b) && a.mode.clash b.mode)

end Mutual
