import Mutual.Formation

/-! Exhaustive search for result view formation: soundness of `callOkF`, verdict
    equivalence `callOkF = inlineOkF`, and the calls that only `callOkNF` accepts. -/

open Mutual

def places : List Path := [[0], [0, 0], [0, 1], [1]]
def rels : List Path := [[], [0], [1]]
def modes : List Mode := [.R, .W]

def upTo (xs : List α) : Nat → List (List α)
  | 0 => [[]]
  | n + 1 => [] :: (xs.flatMap fun x => (upTo xs n).map (x :: ·))

def product (xs : List (List α)) : List (List α) :=
  xs.foldr (fun choices rest => choices.flatMap fun x => rest.map (x :: ·)) [[]]

def fail (message : String) : IO α := throw (IO.userError message)

def prefixes : List Nat → List (List Stmt × List Nat)
  | [] => [([], [])]
  | v :: vs =>
    let rest := prefixes vs
    rest ++ rest.flatMap fun (pre, seen) =>
      places.flatMap fun p => modes.flatMap fun m =>
        (List.range (pre.length + 1)).map fun i =>
          (pre.insertIdx i (.borrow v p m), v :: seen)

def accs (n : Nat) : List BodyAcc :=
  (List.range n).flatMap fun s => rels.flatMap fun r => [BodyOp.R, .W, .move].map fun m => ⟨s, r, m⟩

def calls (seen : List Nat) : List (List BodyAcc × List Arg) :=
  [1, 2].flatMap fun n =>
    (upTo (places.map Arg.place ++ seen.map Arg.view) n).filter (·.length == n)
      |>.flatMap fun args =>
      (upTo (accs n) 1).map fun body => (body, args)

def field (s i : Nat) : ReturnView := .field (.slot s) i

/-- Single views, a choice of two fields, a choice across slots, and two components. -/
def returnOptions : List (List ReturnView) := [
  [.slot 0], [field 0 0], [.choice (field 0 0) (field 0 1)], [.choice (field 0 0) (.slot 1)],
  [.choice (.slot 0) (.slot 1)], [.choice (field 0 0) (.slot 1), .slot 1]]

def hasChoice : ReturnView → Bool
  | .choice .. => true
  | .field v _ => hasChoice v
  | .slot _ => false

def postOptions (seen : List Nat) (returns : List ReturnView) : List Stmt :=
  seen.map (fun v => Stmt.use (.caller v)) ++
    (List.range returns.length).flatMap (fun i => [Stmt.readResult i [], Stmt.readResult i [1]]) ++
    [.access [0] .W, .access [0,0] .W, .access [0,1] .R, .access [1] .W]

structure Witness where
  count : Nat := 0
  first : Option (Prog × Mode) := none
  deriving Inhabited

def Witness.record (w : Witness) (hit : Bool) (pg : Prog) (mode : Mode) : Witness :=
  if hit then ⟨w.count + 1, w.first <|> some (pg, mode)⟩ else w

structure Counts where
  programs : Nat := 0
  formed : Nat := 0
  withChoice : Nat := 0
  verdicts : Nat := 0
  accepted : Nat := 0
  compared : Nat := 0
  choices : Nat := 0
  nfUnsound : Witness := {}
  nfUnsoundR : Witness := {}
  lenient : Witness := {}
  lenientR : Witness := {}
  lenientLoan : Witness := {}
  lenientChoice : Witness := {}
  lenientInlineAccepts : Witness := {}
  diverge : Witness := {}
  divergeChoice : Witness := {}
  divergeNoConditions : Witness := {}
  deriving Inhabited

def check (pg : Prog) (counts : Counts) : IO Counts := do
  let formed := wellFormed pg
  let choice := pg.returns.any hasChoice
  let picks := product (resultPlaces pg)
  let live := viewArgsLiveOut pg
  let disjoint := slotsDisjoint pg
  let stores := noStoreMoved pg
  let compare := live && disjoint && stores
  let mut c := {counts with
    programs := counts.programs + 1
    formed := counts.formed + formed.toNat
    withChoice := counts.withChoice + choice.toNat}
  for mode in modes do
    let call := callOkF pg mode
    let inl := inlineOkF pg mode
    let nf := callOkNF pg mode
    let allSafe := picks.all fun pick => runtimeOkF pg mode pick
    if call && !allSafe then fail s!"callOkF_runtimeOkF: {repr (pg, mode)}"
    if call && !inl then fail s!"callOkF_inlineOkF: {repr (pg, mode)}"
    if nf && !call && inl then fail s!"callOkNF accepts, callOkF rejects, inlineOkF accepts: {repr (pg, mode)}"
    if mode == .R && (call != callOk pg || inl != inlineOk pg) then fail s!"R differs from model: {repr pg}"
    c := {c with
      verdicts := c.verdicts + 1
      accepted := c.accepted + call.toNat
      compared := c.compared + compare.toNat
      choices := c.choices + picks.length
      nfUnsound := c.nfUnsound.record (nf && !allSafe) pg mode
      nfUnsoundR := c.nfUnsoundR.record (nf && !allSafe && mode == .R) pg mode
      lenient := c.lenient.record (nf && !call) pg mode
      lenientR := c.lenientR.record (nf && !call && mode == .R) pg mode
      lenientLoan := c.lenientLoan.record (nf && !call && !pg.pre.isEmpty) pg mode
      lenientChoice := c.lenientChoice.record (nf && !call && choice) pg mode
      lenientInlineAccepts := c.lenientInlineAccepts.record (nf && !call && inl) pg mode
      diverge := c.diverge.record (compare && call != inl) pg mode
      divergeChoice := c.divergeChoice.record (compare && call != inl && choice) pg mode
      divergeNoConditions := c.divergeNoConditions.record (formed && call != inl) pg mode}
  return c

def report (c : Counts) : IO Unit := do
  IO.println s!"programs {c.programs}, well-formed {c.formed}, with choice {c.withChoice}"
  IO.println s!"verdicts (both modes) {c.verdicts}, callOkF accepted {c.accepted}, compared under conditions {c.compared}, origin choices {c.choices}"
  for (name, w) in [
      ("callOkNF accepts but some origin choice violates at runtime", c.nfUnsound),
      ("  of which in mode R", c.nfUnsoundR),
      ("callOkNF accepts, callOkF rejects", c.lenient),
      ("  of which in mode R", c.lenientR),
      ("  of which with a caller loan in pre", c.lenientLoan),
      ("  of which with a choice return", c.lenientChoice),
      ("  of which inlineOkF accepts", c.lenientInlineAccepts),
      ("callOkF != inlineOkF under conditions", c.diverge),
      ("  of which with a choice return", c.divergeChoice),
      ("callOkF != inlineOkF without conditions (well-formed)", c.divergeNoConditions)] do
    IO.println s!"{name}: {w.count}"
    if let some (pg, mode) := w.first then IO.println s!"  e.g. {repr mode} {repr pg}"

def main : IO Unit := do
  let mut counts := {}
  let pres := prefixes [0, 1]
  for seen in (pres.map Prod.snd).eraseDups do
    let scopedCalls := calls seen
    for (pre, scope) in pres do
      if scope != seen || pre.length > 1 then continue
      for returns in returnOptions do
        let inputs := scopedCalls.filter fun (_, actuals) =>
          actuals.length == 2 || returns.all fun v => v.origins.all (·.1 == 0)
        for post in upTo (postOptions seen returns) 2 do
          for (body, actuals) in inputs do
            let pg : Prog := {pre, body, args := actuals, post, returns}
            counts ← check pg counts
  report counts
  if counts.lenient.count == 0 then fail "missing lenient-call witness"

