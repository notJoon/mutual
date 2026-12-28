/-!
# Core model for the `use` footprint thesis

A caller runs straight-line code around a single call to a private helper.
Places are field paths. Two places overlap when one is a prefix of the other.

Three event traces are compared:
* `inlineTrace`: the helper body pasted into the caller (the code before extraction).
* `runtimeTrace`: the call as it runs. Each place argument becomes a temporary view
  that protects the locations the body accesses until the call returns.
* `summaryTrace`: what the call checker sees. It uses only the footprint summary,
  never the body.

A trace is accepted when no loan is hit by a foreign conflicting event before
a later use of its owner (`violates = false`).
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

/-- One access in the helper body, relative to a parameter slot. -/
structure Acc where
  slot : Nat
  path : Path
  mode : Mode
  deriving DecidableEq, Repr

inductive Arg
  /-- A caller place borrowed at the argument position. -/
  | place (p : Path)
  /-- A caller view variable passed as is. -/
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
  body : List Acc
  args : List Arg
  post : List Stmt
  deriving Repr

inductive Tag
  | user (v : Nat)
  | tmp (s : Nat)
  deriving DecidableEq, Repr

inductive Ev
  | create (t : Tag) (p : Path) (m : Mode)
  | acc (via : Option Tag) (p : Path) (m : Mode)
  | touch (t : Tag)
  deriving DecidableEq, Repr

def Ev.isUseOf (t : Tag) : Ev → Bool
  | .acc (some t') _ _ => t' == t
  | .touch t' => t' == t
  | _ => false

/-- The event is a foreign access that conflicts with loan `(p, m)` owned by `t`. -/
def Ev.hits (t : Tag) (p : Path) (m : Mode) : Ev → Bool
  | .create t' q m' => t' != t && overlap p q && m.clash m'
  | .acc via q m' => via != some t && overlap p q && m.clash m'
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

/-- Origin and mode of a caller view: its first borrow in the program. -/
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

/-- The caller place an access lands on, and the tag it goes through. -/
def target (pg : Prog) (viaTmp : Bool) (a : Acc) : Option Tag × Path :=
  match pg.args[a.slot]? with
  | some (.place q) => (if viaTmp then some (.tmp a.slot) else none, q ++ a.path)
  | some (.view v) => (some (.user v), (originOf pg v).1 ++ a.path)
  | none => (none, a.path)

def isPlaceSlot (pg : Prog) (s : Nat) : Bool :=
  match pg.args[s]? with
  | some (.place _) => true
  | _ => false

def accEv (pg : Prog) (viaTmp : Bool) (a : Acc) : Ev :=
  .acc (target pg viaTmp a).1 (target pg viaTmp a).2 a.mode

/-- Loans that protect a place slot for the whole call. -/
def createEvs (pg : Prog) (as : List Acc) : List Ev :=
  (as.filter (isPlaceSlot pg ·.slot)).map fun a => .create (.tmp a.slot) (target pg true a).2 a.mode

def touchTmps (pg : Prog) : List Ev :=
  (List.range pg.args.length).filterMap fun s => if isPlaceSlot pg s then some (.touch (.tmp s)) else none

def touchViews (pg : Prog) : List Ev :=
  pg.args.filterMap fun | .view v => some (.touch (.user v)) | _ => none

def wrap (pg : Prog) (mid : List Ev) : List Ev :=
  pg.pre.map (stmtEv pg) ++ mid ++ pg.post.map (stmtEv pg)

def inlineTrace (pg : Prog) : List Ev :=
  wrap pg (pg.body.map (accEv pg false))

def runtimeTrace (pg : Prog) : List Ev :=
  wrap pg (createEvs pg pg.body ++ pg.body.map (accEv pg true) ++ touchTmps pg)

/-- The call checker: entry loans from the summary, view arguments live through the call. -/
def summaryTrace (pg : Prog) (sum : List Acc) : List Ev :=
  wrap pg (createEvs pg sum ++ sum.map (accEv pg true) ++ touchTmps pg ++ touchViews pg)

/-! ## Summary -/

def joinInto (acc : List Acc) (a : Acc) : List Acc :=
  if acc.any (fun e => e.slot == a.slot && e.path == a.path) then
    acc.map fun e => if e.slot == a.slot && e.path == a.path then { e with mode := e.mode.max a.mode } else e
  else acc ++ [a]

/-- Join modes per path, then drop entries an ancestor already covers. -/
def summarize (body : List Acc) : List Acc :=
  let j := body.foldl joinInto []
  j.filter fun e => !j.any fun a =>
    a.slot == e.slot && a.path != e.path && a.path.isPrefixOf e.path && e.mode.le a.mode

def inlineOk (pg : Prog) : Bool := !violates (inlineTrace pg)
def runtimeOk (pg : Prog) : Bool := !violates (runtimeTrace pg)
def callOk (pg : Prog) : Bool := !violates (summaryTrace pg (summarize pg.body))

/-! ## Side conditions of the verdict equivalence (spec §8) -/

def mentions (v : Nat) : Stmt → Bool
  | .use w => w == v
  | _ => false

/-- Every view passed to the call is used after it. -/
def viewArgsLiveOut (pg : Prog) : Bool :=
  pg.args.all fun | .view v => pg.post.any (mentions v) | _ => true

/-- Accesses through different slots never conflict on the caller's places. -/
def slotsDisjoint (pg : Prog) : Bool :=
  pg.body.all fun a => pg.body.all fun b =>
    a.slot == b.slot ||
      !(overlap (target pg false a).2 (target pg false b).2 && a.mode.clash b.mode)

end Mutual
