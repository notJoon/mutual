-- program: vm
-- expect: 798659706
-- A stack bytecode VM with call frames, error reporting and a peephole optimizer
-- (constant folding, then no-op removal with jump retargeting). Every program runs
-- before and after optimization; results and step counts go into the checksum.
-- Expected value: independent Python model (scratchpad/programs/vm/model.py).

copy type Instr =
    | Push(u64) | Add | Sub | Mul | Lt | Jmp(usize) | Jz(usize)
    | Load(usize) | Store(usize) | Call(usize) | Ret | Halt | Nop

copy type Fault =
    | StackOverflow | StackUnderflow | BadJump | BadSlot
    | CallOverflow | CallUnderflow | OutOfSteps

type Pop = Popped(u64) | Underflow
copy type Step = Next | Stop(u64) | Trap(Fault)
copy type Outcome = Done(u64) | Failed(Fault, usize)

pub copy type Frame(ret: usize, slots: [u64; 4])
type Stack(data: [u64; 16], sp: usize)
pub type CallFrames(pub entries: [Frame; 16], depth: usize)
type Control(pc: usize, steps: u64)
type Vm(stack: Stack, frames: CallFrames, ctrl: Control)

fn blank() -> Frame = Frame(0, [0; 4])

-- &out guarantees a fully initialized VM on every normal return.
fn init_vm(vm: &out Vm) {
    *vm := Vm(
        stack: Stack([0; 16], 0),
        frames: CallFrames([blank(); 16], 0),
        ctrl: Control(0, 0),
    )
}

pub fn current_frame(frames: &CallFrames) -> &Frame from frames.entries {
    &frames.entries[frames.depth]
}

trait StackOps<a> {
    fn push(stack: &mut a, v: u64) -> Step
    fn pop(stack: &mut a) -> Pop
}

instance StackOps<Stack> {
    fn push(stack: &mut Stack, v: u64) -> Step {
        if stack.sp >= 16 { return Trap(StackOverflow) }
        stack.data[stack.sp] := v
        stack.sp += 1
        Next
    }

    fn pop(stack: &mut Stack) -> Pop {
        if stack.sp == 0 { return Underflow }
        stack.sp -= 1
        Popped(stack.data[stack.sp])
    }
}

fn apply(op: Instr, a: u64, b: u64) -> u64 {
    match op { Add -> a +% b; Sub -> a -% b; Mul -> a *% b; Lt -> if a < b { 1 } else { 0 }; _ -> 0 }
}

fn binary(stack: &mut Stack, op: Instr) -> Step {
    b = match stack.pop() { Popped(v) -> v; Underflow -> return Trap(StackUnderflow) }
    a = match stack.pop() { Popped(v) -> v; Underflow -> return Trap(StackUnderflow) }
    stack.push(apply(op, a, b))
}

fn jump(ctrl: &mut Control, target: usize, len: usize) -> Step {
    if target >= len { return Trap(BadJump) }
    ctrl.pc := target
    Next
}

fn exec(vm: &mut Vm, ins: Instr, len: usize) -> Step {
    match ins {
        -- Methods borrow the receiver exclusively. Ordinary calls spell out &mut.
        Push(v) -> vm.stack.push(v)
        Add | Sub | Mul | Lt -> binary(&mut vm.stack, ins)
        Jmp(t) -> jump(&mut vm.ctrl, t, len)
        Jz(t) -> match vm.stack.pop() {
            Underflow -> Trap(StackUnderflow)
            Popped(c) -> if c == 0 { jump(&mut vm.ctrl, t, len) } else { Next }
        }
        Load(s) -> {
            if s >= 4 { return Trap(BadSlot) }
            -- The frame view stays valid across an exclusive borrow of the stack.
            frame = current_frame(&vm.frames)
            stack = &mut vm.stack
            stack.push(frame.slots[s])
        }
        Store(s) -> {
            if s >= 4 { return Trap(BadSlot) }
            match vm.stack.pop() {
                Underflow -> Trap(StackUnderflow)
                Popped(v) -> {
                    vm.frames.entries[vm.frames.depth].slots[s] := v
                    Next
                }
            }
        }
        Call(t) -> {
            if vm.frames.depth + 1 >= 16 { return Trap(CallOverflow) }
            vm.frames.depth += 1
            vm.frames.entries[vm.frames.depth] := Frame(vm.ctrl.pc, [0; 4])
            jump(&mut vm.ctrl, t, len)
        }
        Ret -> {
            if vm.frames.depth == 0 { return Trap(CallUnderflow) }
            -- The view borrows only entries, so changing depth preserves the old frame.
            frame = current_frame(&vm.frames)
            vm.frames.depth -= 1
            vm.ctrl.pc := frame.ret
            Next
        }
        Halt -> match vm.stack.pop() {
            Underflow -> Trap(StackUnderflow)
            Popped(top) -> Stop(top)
        }
        Nop -> Next
    }
}

-- Runs from pc 0 until Halt or a fault. A fault reports the pc of the faulting instruction.
fn run(vm: &mut Vm, code: &[Instr]) -> Outcome {
    loop {
        at = vm.ctrl.pc
        if at >= code.len() { return Failed(BadJump, at) }
        if vm.ctrl.steps >= 6000 { return Failed(OutOfSteps, at) }
        vm.ctrl.steps += 1
        vm.ctrl.pc := at + 1
        match exec(&mut vm, code[at], code.len()) {
            Next -> {}
            Stop(v) -> return Done(v)
            Trap(f) -> return Failed(f, at)
        }
    }
}

-- Peephole optimizer.
fn is_nop(i: Instr) -> bool {
    match i { Nop -> true; _ -> false }
}

type Target = JumpTo(usize) | NoTarget

fn target_of(i: Instr) -> Target {
    match i { Jmp(t) -> JumpTo(t); Jz(t) -> JumpTo(t); Call(t) -> JumpTo(t); _ -> NoTarget }
}

fn is_target(code: &[Instr], at: usize) -> bool {
    mut i: usize = 0
    while i < code.len() {
        match target_of(code[i]) {
            JumpTo(t) -> if t == at { return true }
            NoTarget -> {}
        }
        i += 1
    }
    false
}

-- Index of the next non-Nop after `i`, or code.len(). Sets `entered` when a jump
-- lands anywhere in (i, result], which forbids merging across it.
fn next_real(code: &[Instr], i: usize, entered: &mut bool) -> usize {
    mut j = i + 1
    while j < code.len() {
        if is_target(code, j) {
            *entered := true
        }
        if not is_nop(code[j]) {
            break
        }
        j += 1
    }
    j
}

fn is_binary(i: Instr) -> bool {
    match i { Add | Sub | Mul | Lt -> true; _ -> false }
}

-- Folds one `push a; push b; op` starting at `i` into nops followed by `push r`.
fn fold_at(code: &mut [Instr], i: usize) -> bool {
    match code[i] {
        Push(a) -> {
            mut entered = false
            j = next_real(code, i, &mut entered)
            if j >= code.len() { return false }
            match code[j] {
                Push(b) -> {
                    k = next_real(code, j, &mut entered)
                    if k >= code.len() or entered { return false }
                    op = code[k]
                    if not is_binary(op) { return false }
                    code[i] := Nop
                    code[j] := Nop
                    code[k] := Push(apply(op, a, b))
                    true
                }
                _ -> false
            }
        }
        _ -> false
    }
}

fn fold(code: &mut [Instr]) -> u32 {
    mut total: u32 = 0
    mut changed = true
    while changed {
        changed := false
        mut i: usize = 0
        while i < code.len() {
            if fold_at(&mut code, i) {
                total += 1
                changed := true
            }
            i += 1
        }
    }
    total
}

-- Number of real instructions before `t`: the new address of `t` after compaction.
fn relocate(code: &[Instr], t: usize) -> usize {
    if t >= code.len() { return t }
    mut n: usize = 0
    mut i: usize = 0
    while i < t {
        if not is_nop(code[i]) {
            n += 1
        }
        i += 1
    }
    n
}

fn with_target(i: Instr, t: usize) -> Instr {
    match i { Jmp(_) -> Jmp(t); Jz(_) -> Jz(t); Call(_) -> Call(t); _ -> i }
}

-- Removes nops, retargets jumps, and pads the tail with nops.
fn compact(code: &mut [Instr]) -> usize {
    -- retarget first, while the nop positions are still intact
    mut i: usize = 0
    while i < code.len() {
        match target_of(code[i]) {
            JumpTo(t) -> { code[i] := with_target(code[i], relocate(code, t)) }
            NoTarget -> {}
        }
        i += 1
    }
    mut w: usize = 0
    mut r: usize = 0
    while r < code.len() {
        ins = code[r]
        if not is_nop(ins) {
            code[w] := ins
            w += 1
        }
        r += 1
    }
    live = w
    while w < code.len() { code[w] := Nop; w += 1 }
    live
}

-- Checksum.
fn mix(h: &mut u64, v: u64) {
    *h := (*h * 131 + v % 1000000007 + 1) % 1000000007
}

fn fault_code(f: Fault) -> u64 {
    match f {
        StackOverflow -> 1; StackUnderflow -> 2; BadJump -> 3; BadSlot -> 4
        CallOverflow -> 5; CallUnderflow -> 6; OutOfSteps -> 7
    }
}

-- Returns (result, executed instructions). A fault is reported as 1000000 + its code.
fn record(h: &mut u64, code: &[Instr]) -> (u64, u64) {
    mut vm: Vm
    init_vm(&out vm)
    r = match run(&mut vm, code) {
        Done(v) -> v
        Failed(f, at) -> {
            mix(&mut h, widen(at))
            1000000 + fault_code(f)
        }
    }
    mix(&mut h, r)
    mix(&mut h, vm.ctrl.steps)
    (r, vm.ctrl.steps)
}

-- The baseline must be consumed exactly once, even when either run faults.
linear type Baseline(result: u64, steps: u64)

fn baseline(h: &mut u64, code: &[Instr]) -> Baseline {
    (result, steps) = record(&mut h, code)
    Baseline(result, steps)
}

fn verify(h: &mut u64, before: Baseline, after: (u64, u64)) {
    Baseline(result, steps) = before
    (optimized, new_steps) = after
    mix(&mut h, if result == optimized { 1 } else { 0 })
    mix(&mut h, if new_steps < steps { 1 } else { 0 })
}

fn both(h: &mut u64, code: &mut [Instr]) {
    before = baseline(&mut h, code)
    folds = fold(&mut code)
    live = compact(&mut code)
    after = record(&mut h, code)
    verify(&mut h, before, after)
    mix(&mut h, if folds > 0 { 1 } else { 0 })
    mix(&mut h, if live < code.len() { 1 } else { 0 })
}

fn main() -> u64 {
    mut h: u64 = 0

    -- iterative factorial of n = 4 + 3 * 2, decrementing by 3 - 2
    mut factorial: [Instr; 25] = [
        Push(4), Push(3), Push(2), Mul, Add, Store(0),
        Push(1), Store(1),
        Push(0), Load(0), Lt, Jz(23),
        Load(1), Load(0), Mul, Store(1),
        Load(0), Push(3), Push(2), Sub, Sub, Store(0),
        Jmp(8),
        Load(1), Halt,
    ]
    both(&mut h, &mut factorial)

    -- recursive fibonacci(6 + 6)
    mut fib: [Instr; 22] = [
        Push(6), Push(6), Add, Call(5), Halt,
        Store(0), Load(0), Push(2), Lt, Jz(12),
        Load(0), Ret,
        Load(0), Push(1), Sub, Call(5),
        Load(0), Push(2), Sub, Call(5),
        Add, Ret,
    ]
    both(&mut h, &mut fib)

    -- sum of 1..=10*10
    mut sum: [Instr; 19] = [
        Push(10), Push(10), Mul, Store(0),
        Push(0), Store(1),
        Load(0), Jz(17),
        Load(1), Load(0), Add, Store(1),
        Load(0), Push(1), Sub, Store(0),
        Jmp(6),
        Load(1), Halt,
    ]
    both(&mut h, &mut sum)

    -- folding `push 0; push 1; add` would be wrong: pc 1 is a jump target
    mut entry: [Instr; 11] = [
        Push(0), Push(1), Add, Store(0), Load(0),
        Load(0), Push(5), Lt, Jz(10), Jmp(1),
        Halt,
    ]
    both(&mut h, &mut entry)

    mut underflow: [Instr; 5] = [Push(2), Push(3), Add, Add, Halt]
    both(&mut h, &mut underflow)

    mut overflow: [Instr; 2] = [Push(1), Jmp(0)]
    both(&mut h, &mut overflow)

    mut wild: [Instr; 4] = [Push(1), Push(1), Lt, Jmp(99)]
    both(&mut h, &mut wild)

    mut deep: [Instr; 1] = [Call(0)]
    both(&mut h, &mut deep)

    mut orphan: [Instr; 2] = [Nop, Ret]
    both(&mut h, &mut orphan)

    mut slot: [Instr; 2] = [Load(4), Halt]
    both(&mut h, &mut slot)

    mut spin: [Instr; 2] = [Nop, Jmp(0)]
    both(&mut h, &mut spin)

    h
}
