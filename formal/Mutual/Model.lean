/-!
# Core model for the `use` footprint thesis

A caller runs straight-line code around a single call to a private helper.
Places are field paths. Two places overlap when one is a prefix of the other.

Three event traces are compared:
* `inlineTrace`: the helper body pasted into the caller (the code before extraction).
* `runtimeTrace`: the call as it runs. Each argument becomes a temporary view
  that protects the locations the body accesses until the call returns.
* `summaryTrace`: what the call checker sees. It uses only the footprint summary,
  never the body.

Acceptance requires that no loan be hit
by a foreign conflicting event before a later use of its owner (`violates = false`).
-/

namespace Mutual

inductive Mode
  | R
  | W
  deriving DecidableEq, Repr

/-- `a ≤ b` in `R < W`. -/
def Mode.le : Mode → Mode → Bool
  | .R, _ => true
  | .W, .W => true
  | .W, .R => false

def Mode.max : Mode → Mode → Mode
  | .R, m => m
  | .W, _ => .W

/-- Two accesses conflict when at least one writes. -/
def Mode.clash : Mode → Mode → Bool
  | .R, .R => false
  | _, _ => true

abbrev Path := List Nat

def overlap (p q : Path) : Bool := p.isPrefixOf q || q.isPrefixOf p

/-- A body operation or footprint entry, relative to a parameter slot. -/
structure SlotAccess (α : Type) where
  slot : Nat
  path : Path
  mode : α
  deriving DecidableEq, Repr

abbrev Acc := SlotAccess Mode

inductive BodyOp
  | R | W | move
  deriving DecidableEq, Repr

abbrev BodyAcc := SlotAccess BodyOp

/-- A move takes the value out. Its loan effect is a write at that very path. -/
def BodyAcc.effect (a : BodyAcc) : Acc :=
  ⟨a.slot, a.path, match a.mode with | .R => .R | .W | .move => .W⟩

/-- Until the exact slot and path are stored again, overlapping parts of that
    slot are uninitialized. Disjoint fields remain available. -/
def restoresMoves : List BodyAcc → Bool
  | [] => true
  | a :: rest =>
    (a.mode != .move ||
      rest.find? (fun b => b.slot == a.slot && overlap a.path b.path) ==
        some ⟨a.slot, a.path, .W⟩) && restoresMoves rest

inductive Arg
  /-- A caller place borrowed at the argument position. -/
  | place (p : Path)
  /-- A caller view variable reborrowed for this slot. -/
  | view (v : Nat)
  deriving DecidableEq, Repr

/-- Caller statements other than the call. -/
inductive Stmt
  | access (p : Path) (m : Mode)
  | borrow (v : Nat) (p : Path) (m : Mode)
  | use (v : Nat)
  deriving DecidableEq, Repr

structure Prog where
  pre : List Stmt
  body : List BodyAcc
  args : List Arg
  post : List Stmt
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

/-- The event is a foreign access that conflicts with loan `(p, m)` owned by `t`. -/
def Ev.hits (t : Tag) (p : Path) (m : Mode) : Ev → Bool
  | .create t' q m' => !authorized (some t') t m' m && overlap p q && m.clash m'
  | .acc via q m' => !authorized via t m' m && overlap p q && m.clash m'
  | .touch _ => false

/-- The loan is hit and its owner is used afterwards. -/
def loanBroken (t : Tag) (p : Path) (m : Mode) : List Ev → Bool
  | [] => false
  | e :: rest => (e.hits t p m && rest.any (·.isUseOf t)) || loanBroken t p m rest

def violates : List Ev → Bool
  | [] => false
  | e :: rest =>
    (match e with
     | .create t p m => loanBroken t p m rest
     | _ => false) || violates rest

/-! ## Traces -/

/-- Check declarations in order, carrying the declared view IDs across the call. -/
def declaredAfter : List Nat → List Stmt → Option (List Nat)
  | seen, [] => some seen
  | seen, .borrow v _ _ :: rest =>
    if v ∈ seen then none else declaredAfter (v :: seen) rest
  | seen, .use v :: rest => if v ∈ seen then declaredAfter seen rest else none
  | seen, .access _ _ :: rest => declaredAfter seen rest

def validSlot (pg : Prog) (s : Nat) : Bool := s < pg.args.length

def wellFormed (pg : Prog) : Bool :=
  match declaredAfter [] pg.pre with
  | none => false
  | some seen =>
    (pg.args.all fun | .view v => seen.contains v | .place _ => true) &&
    pg.body.all (validSlot pg ·.slot) && restoresMoves pg.body && (declaredAfter seen pg.post).isSome

/-- Origin and mode of a caller view: its unique declaration in a well-formed program. -/
def originOf (pg : Prog) (v : Nat) : Path × Mode :=
  match (pg.pre ++ pg.post).findSome? (fun
      | .borrow w p m => if w = v then some (p, m) else none
      | _ => none) with
  | some pm => pm
  | none => ([], .R)

def stmtEv (pg : Prog) : Stmt → Ev
  | .access p m => .acc none p m
  | .borrow v p m => .create (.user v) p m
  | .use v => .acc (some (.user v)) (originOf pg v).1 (originOf pg v).2

def parent (pg : Prog) (s : Nat) : Option Nat :=
  match pg.args[s]? with
  | some (.view v) => some v
  | _ => none

def slotTag (pg : Prog) (s : Nat) := Tag.tmp s (parent pg s)

def viaOf (pg : Prog) (viaTmp : Bool) (s : Nat) : Option Tag :=
  if viaTmp then some (slotTag pg s) else (parent pg s).map Tag.user

def base (pg : Prog) (s : Nat) : Path :=
  match pg.args[s]? with
  | some (.place q) => q
  | some (.view v) => (originOf pg v).1
  | none => []

def target (pg : Prog) (viaTmp : Bool) (a : Acc) : Option Tag × Path :=
  (viaOf pg viaTmp a.slot, base pg a.slot ++ a.path)

def accEv (pg : Prog) (viaTmp : Bool) (a : Acc) : Ev :=
  .acc (target pg viaTmp a).1 (target pg viaTmp a).2 a.mode

/-- Loans that protect an argument slot for the whole call. -/
def createEvs (pg : Prog) (as : List Acc) : List Ev :=
  (as.filter (validSlot pg ·.slot)).map fun a => .create (slotTag pg a.slot) (target pg true a).2 a.mode

def touchTmps (pg : Prog) : List Ev :=
  (List.range pg.args.length).map fun s => .touch (slotTag pg s)

def touchViews (pg : Prog) : List Ev :=
  pg.args.filterMap fun | .view v => some (.touch (.user v)) | _ => none

def wrap (pg : Prog) (mid : List Ev) : List Ev :=
  pg.pre.map (stmtEv pg) ++ mid ++ pg.post.map (stmtEv pg)

/-- The view must be live through the access itself, even at its last use. -/
def inlineEvs (pg : Prog) (a : Acc) : List Ev :=
  accEv pg false a :: ((parent pg a.slot).map fun v => Ev.touch (.user v)).toList

def inlineTrace (pg : Prog) : List Ev :=
  wrap pg (pg.effects.flatMap (inlineEvs pg))

def runtimeTrace (pg : Prog) : List Ev :=
  wrap pg (createEvs pg pg.effects ++ pg.effects.map (accEv pg true) ++ touchTmps pg)

/-- The call checker: entry loans from the summary, view arguments live through the call. -/
def summaryTrace (pg : Prog) (sum : List Acc) : List Ev :=
  wrap pg (createEvs pg sum ++ sum.map (accEv pg true) ++ touchTmps pg ++ touchViews pg)

/-! ## Summary -/

def joinInto (acc : List Acc) (a : Acc) : List Acc :=
  if acc.any (fun e => e.slot == a.slot && e.path == a.path) then
    acc.map fun e => if e.slot == a.slot && e.path == a.path then { e with mode := e.mode.max a.mode } else e
  else acc ++ [a]

/-- Join modes per path, then drop entries an ancestor already covers. -/
def compact (body : List Acc) : List Acc :=
  let j := body.foldl joinInto []
  j.filter fun e => !j.any fun a =>
    a.slot == e.slot && a.path != e.path && a.path.isPrefixOf e.path && e.mode.le a.mode

def summarize (body : List BodyAcc) : List Acc := compact (body.map BodyAcc.effect)

def inlineOk (pg : Prog) : Bool := !violates (inlineTrace pg)
def runtimeOk (pg : Prog) : Bool := !violates (runtimeTrace pg)
def callOk (pg : Prog) : Bool :=
  !violates (summaryTrace pg (summarize pg.body))

/-! Alternative move entries for testing the footprint rule. -/

def moveAsRead (a : BodyAcc) : Acc :=
  if a.mode == .move then ⟨a.slot, a.path, .R⟩ else a.effect

def moveAtRoot (a : BodyAcc) : Acc :=
  if a.mode == .move then ⟨a.slot, [], .W⟩ else a.effect

def callWithEffect (pg : Prog) (effect : BodyAcc → Acc) : Bool :=
  !violates (summaryTrace pg (compact (pg.body.map effect)))

/-! ## Side conditions of the verdict equivalence (spec §8) -/

def mentions (v : Nat) : Stmt → Bool
  | .use w => w == v
  | _ => false

/-- Every view passed to the call is used after it. -/
def viewArgsLiveOut (pg : Prog) : Bool :=
  pg.args.all fun | .view v => pg.post.any (mentions v) | _ => true

/-- Accesses through different slots never conflict on the caller's places. -/
def slotsDisjoint (pg : Prog) : Bool :=
  pg.effects.all fun a => pg.effects.all fun b =>
    a.slot == b.slot ||
      !(overlap (target pg false a).2 (target pg false b).2 && a.mode.clash b.mode)

end Mutual
