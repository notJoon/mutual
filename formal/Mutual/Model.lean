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

inductive Stmt
  | access (p : Path) (m : Mode)
  | borrow (v : Nat) (p : Path) (m : Mode)
  | reserveView (v : Nat) | use (v : Nat)
  deriving DecidableEq, Repr

structure Prog where
  pre : List Stmt
  body : List BodyAcc
  args : List Arg
  post : List Stmt
  moved : List Path := []  -- possibly moved after pre, before argument evaluation
  deriving Repr

def Prog.effects (pg : Prog) : List Acc := pg.body.map BodyAcc.effect

inductive Tag
  | user (v : Nat)
  | tmp (s : Nat) (parent : Option Nat)
  deriving DecidableEq, Repr

inductive Ev
  | create (t : Tag) (p : Path) (m : Mode)
  | acc (via : Option Tag) (p : Path) (m : Mode)
  | touch (t : Tag)
  deriving DecidableEq, Repr

/-- A reborrow acts through its parent, but only its own slot owns the temporary. -/
def actsFor (via : Option Tag) : Tag → Bool
  | .user v => match via with
    | some (.tmp _ parent) => parent == some v
    | some (.user w) => w == v
    | none => false
  | t@(.tmp ..) => via == some t

def Ev.isUseOf (t : Tag) : Ev → Bool
  | .acc via _ _ => actsFor via t
  | .touch t' => t' == t
  | _ => false

/-- Acting for a caller view also requires permission for the access mode.
    Temporary tags identify slots, which can have several independent footprint loans. -/
def authorized (via : Option Tag) (t : Tag) (access loan : Mode) : Bool :=
  actsFor via t && match t with
    | .user _ => access.le loan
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

def declaredAfter : List Nat → List Stmt → Option (List Nat)
  | seen, [] => some seen
  | seen, .borrow v _ _ :: rest =>
    if v ∈ seen then none else declaredAfter (v :: seen) rest
  | seen, .use v :: rest | seen, .reserveView v :: rest =>
    if v ∈ seen then declaredAfter seen rest else none
  | seen, .access _ _ :: rest => declaredAfter seen rest

variable (pg : Prog)

def validSlot (s : Nat) : Bool := s < pg.args.length

def originOf (v : Nat) : Path × Mode :=
  ((pg.pre ++ pg.post).findSome? fun
    | .borrow w p m => if w = v then some (p, m) else none
    | _ => none).getD ([], .R)

def stmtEv : Stmt → Ev
  | .access p m => .acc none p m
  | .borrow v p m => .create (.user v) p m
  | .reserveView v => .acc (some (.user v)) (originOf pg v).1 .R
  | .use v => .acc (some (.user v)) (originOf pg v).1 (originOf pg v).2

def parent (s : Nat) : Option Nat :=
  match pg.args[s]? with
  | some (.view v) => some v
  | _ => none

def slotTag (s : Nat) := Tag.tmp s (parent pg s)

def viaOf (viaTmp : Bool) (s : Nat) : Option Tag :=
  if viaTmp then some (slotTag pg s) else (parent pg s).map Tag.user

def base (s : Nat) : Path :=
  match pg.args[s]? with
  | some (.place q) => q
  | some (.view v) => (originOf pg v).1
  | none => []

/-- Verify the definition once on formal parameter roots. The call's
    footprint loans justify treating different formal slots as disjoint. -/
def bodyOk :=
  pg.body.all (validSlot pg ·.slot) && checkRefills (fun s => [[s]]) true true {} pg.body

def wellFormed : Bool :=
  match declaredAfter [] pg.pre with
  | none => false
  | some seen =>
    (pg.args.all fun | .view v => seen.contains v | .place _ => true) &&
    bodyOk pg && (declaredAfter seen pg.post).isSome

def location (a : SlotAccess α) : Path := base pg a.slot ++ a.path

def accEv (viaTmp : Bool) (a : Acc) := Ev.acc (viaOf pg viaTmp a.slot) (location pg a) a.mode

def createOf (a : Acc) := Ev.create (slotTag pg a.slot) (location pg a) a.mode

def createEvs (as : List Acc) := (as.filter (validSlot pg ·.slot)).map (createOf pg)

def touchTmps : List Ev :=
  (List.range pg.args.length).map fun s => .touch (slotTag pg s)

def touchViews : List Ev :=
  pg.args.filterMap fun | .view v => some (.touch (.user v)) | _ => none

def wrap (mid : List Ev) : List Ev :=
  pg.pre.map (stmtEv pg) ++ mid ++ pg.post.map (stmtEv pg)

def inlineEvs (a : Acc) : List Ev :=
  accEv pg false a :: ((parent pg a.slot).map fun v => Ev.touch (.user v)).toList

def inlineTrace : List Ev := wrap pg (pg.effects.flatMap (inlineEvs pg))

def runtimeMid (as : List Acc) :=
  createEvs pg as ++ as.map (accEv pg true) ++ touchTmps pg

def sumMid (as : List Acc) := runtimeMid pg as ++ touchViews pg

def runtimeTrace := wrap pg (runtimeMid pg pg.effects)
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

/-- CFG order: reserve a mutable argument when formed, then evaluate the
    remaining arguments. Activation is the createEvs block in the call traces. -/
inductive ArgStep where
  | reserve (slot : Nat)
  | owner (p : Path) (m : Mode)
  deriving Repr

def ArgStep.stmt : ArgStep → Stmt
  | .reserve s => match pg.args[s]? with
    | some (.view v) => .reserveView v
    | _ => .access (base pg s) .R
  | .owner p m => .access p m

def evaluated : List ArgStep → Prog
  | [] => pg
  | st :: rest => { pg with pre := pg.pre ++ (st :: rest).map (ArgStep.stmt pg) }

/-- The ordinary rule reserves in R. W and none are the eager and unchecked
    reservation rules used in the counterexamples. -/
def argsOk (reserved : List Path) (steps : List ArgStep)
    (loan : Option Mode := some .R) : Bool :=
  match steps with
  | [] => true
  | .reserve s :: rest => validSlot pg s &&
    (parent pg s).all (fun v => (originOf pg v).2 == .W) &&
    !(loan == some .W && reserved.any (overlap (base pg s))) &&
    argsOk (base pg s :: reserved) rest loan
  | .owner p m :: rest =>
    !(reserved.any (fun q => overlap q p && loan.any (·.clash m))) && argsOk reserved rest loan

/-- A reservation remains live from its creation to activation. Find a hit in
    that interval from the loan's perspective, independently of the forward checker. -/
def ArgStep.hits (q : Path) (loan : Mode) : ArgStep → Bool
  | .owner p m => overlap q p && loan.clash m
  | .reserve s => overlap q (base pg s) && loan.clash .R

def reservationViolation (mode : Mode) : List ArgStep → Bool
  | [] => false
  | .reserve s :: rest => rest.any (ArgStep.hits pg (base pg s) mode) ||
      reservationViolation mode rest
  | .owner _ _ :: rest => reservationViolation mode rest

def entryOk (sum : List Acc) := sum.all fun a => clearAt pg.moved (location pg a)

def Stmt.storage (st : Stmt) : BodyAcc :=
  let p := match st with
    | .access p _ | .borrow _ p _ => p
    | .use v | .reserveView v => (originOf pg v).1
  ⟨0, p, match st with | .access _ .W => .W | _ => .R⟩

def checkStorage (moved : List Path) (stmts : List Stmt) :=
  walkStorage true (fun _ => []) moved (stmts.map (Stmt.storage pg))

/-- Taking an address does not load its contents. The activation footprint
    checks those contents after all owner expressions have been evaluated. -/
def argStorage (steps : List ArgStep) : List Stmt :=
  steps.filterMap fun | .owner p m => some (.access p m) | .reserve _ => none

/-- Execute the extracted block and its continuation with the same storage rules. -/
def region (strict : Bool) (pg : Prog) (dead : List Path) :=
  (walkStorage strict (base pg) dead pg.body).bind fun after =>
    walkStorage strict (fun _ => []) after (pg.post.map (Stmt.storage pg))

def executionReadsUninit (dead : List Path) (steps : List ArgStep := []) :=
  ((execBody (fun _ => []) dead ((argStorage steps).map (Stmt.storage pg))).bind
    (region false (evaluated pg steps))).isNone

def noStoreMoved := pg.body.all fun a =>
  !a.mode.store || clearAt pg.moved (location pg a)

def inlineOk :=
  bodyOk pg && (region true pg pg.moved).isSome && !violates (inlineTrace pg)

def runtimeOk (steps : List ArgStep := []) :=
  !reservationViolation pg .R steps && !violates (runtimeTrace (evaluated pg steps))

def checkedCall :=
  bodyOk pg && entryOk pg (summarize pg.body) && (checkStorage pg pg.moved pg.post).isSome &&
    !violates (summaryTrace pg (summarize pg.body))

def callWithReservation (steps : List ArgStep) (loan : Option Mode) :=
  argsOk pg [] steps loan && (checkStorage pg pg.moved (argStorage steps)).any fun moved =>
    checkedCall { evaluated pg steps with moved }

def callOk (steps : List ArgStep := []) := callWithReservation pg steps (some .R)

def moveAsRead (a : BodyAcc) : Acc :=
  if a.mode == .move then ⟨a.slot, a.path, .R⟩ else a.effect

def moveAtRoot (a : BodyAcc) : Acc :=
  if a.mode == .move then ⟨a.slot, [], .W⟩ else a.effect

def callWithEffect (effect : BodyAcc → Acc) : Bool :=
  !violates (summaryTrace pg (compact (pg.body.map effect)))

def mentions (v : Nat) : Stmt → Bool
  | .use w => w == v
  | _ => false

def viewArgsLiveOut : Bool :=
  pg.args.all fun | .view v => pg.post.any (mentions v) | _ => true

def slotsDisjoint : Bool :=
  pg.effects.all fun a => pg.effects.all fun b =>
    a.slot == b.slot ||
      !(overlap (location pg a) (location pg b) && a.mode.clash b.mode)

end Mutual
