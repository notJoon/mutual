-- program: vm
-- expect: 798659706
-- A stack bytecode VM with call frames, error reporting and a peephole optimizer
-- (constant folding plus no-op removal with jump retargeting). Every program is run
-- before and after optimization; results and executed instruction counts are mixed
-- into the checksum. Stack depth 16, call depth 16, 4 local slots per frame.
-- The expected value was computed by an independent Python model of the same VM
-- (scratchpad/programs/vm/model.py).

copy type Instr =
    | Push(u64)
    | Add
    | Sub
    | Mul
    | Lt
    | Jmp(usize)
    | Jz(usize)
    | Load(usize)
    | Store(usize)
    | Call(usize)
    | Ret
    | Halt
    | Nop

copy type Fault =
    | StackOverflow
    | StackUnderflow
    | BadJump
    | BadSlot
    | CallOverflow
    | CallUnderflow
    | OutOfSteps

copy type Status = Good | Bad(Fault)
copy type Step = Next | Stop(u64) | Trap(Fault)
copy type Outcome = Done(u64) | Failed(Fault, usize)

copy type Frame(ret: usize, slots: [u64; 4])

type Vm(
    stack: [u64; 16],
    sp: usize,
    frames: [Frame; 16],
    depth: usize,
    pc: usize,
    steps: u64,
)

-- array literals of u64 need typed elements (bugs/vm_2.mt)
fn blank() -> Frame {
    z: u64 = 0
    Frame(ret: 0, slots: [z, z, z, z])
}

fn new_vm() -> Vm {
    z: u64 = 0
    Vm(
    stack: [z, z, z, z, z, z, z, z, z, z, z, z, z, z, z, z],
    sp: 0,
    frames: [
        blank(), blank(), blank(), blank(), blank(), blank(), blank(), blank(),
        blank(), blank(), blank(), blank(), blank(), blank(), blank(), blank(),
    ],
    depth: 0,
    pc: 0,
    steps: 0,
    )
}

fn push(vm: &mut Vm, v: u64) -> Step {
    if vm.sp >= 16 {
        return Trap(StackOverflow)
    }
    vm.stack[vm.sp] := v
    vm.sp += 1
    Next
}

fn pop(vm: &mut Vm, into: &out u64) -> Status {
    if vm.sp == 0 {
        *into := 0
        return Bad(StackUnderflow)
    }
    vm.sp -= 1
    *into := vm.stack[vm.sp]
    Good
}

fn apply(op: Instr, a: u64, b: u64) -> u64 {
    match op {
        Add -> a +% b
        Sub -> a -% b
        Mul -> a *% b
        Lt -> if a < b { 1 } else { 0 }
        _ -> 0
    }
}

fn binary(vm: &mut Vm, op: Instr) -> Step {
    mut b: u64 = 0
    match pop(&mut *vm, &out b) {
        Bad(f) -> return Trap(f)
        Good -> {}
    }
    mut a: u64 = 0
    match pop(&mut *vm, &out a) {
        Bad(f) -> return Trap(f)
        Good -> {}
    }
    push(&mut *vm, apply(op, a, b))
}

fn jump(vm: &mut Vm, target: usize, len: usize) -> Step {
    if target >= len {
        return Trap(BadJump)
    }
    vm.pc := target
    Next
}

fn exec(vm: &mut Vm, ins: Instr, len: usize) -> Step {
    match ins {
        Push(v) -> push(&mut *vm, v)
        Add -> binary(&mut *vm, ins)
        Sub -> binary(&mut *vm, ins)
        Mul -> binary(&mut *vm, ins)
        Lt -> binary(&mut *vm, ins)
        Jmp(t) -> jump(&mut *vm, t, len)
        Jz(t) -> {
            mut c: u64 = 0
            match pop(&mut *vm, &out c) {
                Bad(f) -> Trap(f)
                Good -> if c == 0 { jump(&mut *vm, t, len) } else { Next }
            }
        }
        Load(s) -> {
            if s >= 4 {
                return Trap(BadSlot)
            }
            v = vm.frames[vm.depth].slots[s]
            push(&mut *vm, v)
        }
        Store(s) -> {
            if s >= 4 {
                return Trap(BadSlot)
            }
            mut v: u64 = 0
            match pop(&mut *vm, &out v) {
                Bad(f) -> Trap(f)
                Good -> {
                    d = vm.depth
                    vm.frames[d].slots[s] := v
                    Next
                }
            }
        }
        Call(t) -> {
            if vm.depth + 1 >= 16 {
                return Trap(CallOverflow)
            }
            vm.depth += 1
            d = vm.depth
            vm.frames[d] := blank()
            vm.frames[d].ret := vm.pc
            jump(&mut *vm, t, len)
        }
        Ret -> {
            if vm.depth == 0 {
                return Trap(CallUnderflow)
            }
            vm.pc := vm.frames[vm.depth].ret
            vm.depth -= 1
            Next
        }
        Halt -> {
            mut top: u64 = 0
            match pop(&mut *vm, &out top) {
                Bad(f) -> Trap(f)
                Good -> Stop(top)
            }
        }
        Nop -> Next
    }
}

-- `return` instead of `break value` (bugs/vm_4.mt).
-- Runs from pc 0 until Halt or a fault. A fault reports the pc of the faulting instruction.
fn run(vm: &mut Vm, code: &[Instr]) -> Outcome {
    loop {
        at = vm.pc
        if at >= code.len() {
            return Failed(BadJump, at)
        }
        if vm.steps >= 6000 {
            return Failed(OutOfSteps, at)
        }
        vm.steps += 1
        vm.pc := at + 1
        match exec(&mut *vm, code[at], code.len()) {
            Next -> {}
            Stop(v) -> return Done(v)
            Trap(f) -> return Failed(f, at)
        }
    }
}

-- Peephole optimizer.

fn is_nop(i: Instr) -> bool {
    match i {
        Nop -> true
        _ -> false
    }
}

-- Jump or call target of an instruction, if it has one.
fn target_of(i: Instr, into: &out usize) -> bool {
    match i {
        Jmp(t) -> {
            *into := t
            true
        }
        Jz(t) -> {
            *into := t
            true
        }
        Call(t) -> {
            *into := t
            true
        }
        _ -> {
            *into := 0
            false
        }
    }
}

fn is_target(code: &[Instr], at: usize) -> bool {
    mut i: usize = 0
    while i < code.len() {
        mut t: usize = 0
        if target_of(code[i], &out t) and t == at {
            return true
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
    match i {
        Add -> true
        Sub -> true
        Mul -> true
        Lt -> true
        _ -> false
    }
}

-- Folds one `push a; push b; op` starting at `i` into nops followed by `push r`.
fn fold_at(code: &mut [Instr], i: usize) -> bool {
    match code[i] {
        Push(a) -> {
            mut entered = false
            j = next_real(code, i, &mut entered)
            if j >= code.len() {
                return false
            }
            match code[j] {
                Push(b) -> {
                    k = next_real(code, j, &mut entered)
                    if k >= code.len() or entered {
                        return false
                    }
                    op = code[k]
                    if not is_binary(op) {
                        return false
                    }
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
            if fold_at(&mut *code, i) {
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
    if t >= code.len() {
        return t
    }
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

-- Removes nops, retargets jumps, and pads the tail with nops.
fn compact(code: &mut [Instr]) -> usize {
    -- retarget first, while the nop positions are still intact
    mut i: usize = 0
    while i < code.len() {
        match code[i] {
            Jmp(t) -> {
                n = relocate(code, t)
                code[i] := Jmp(n)
            }
            Jz(t) -> {
                n = relocate(code, t)
                code[i] := Jz(n)
            }
            Call(t) -> {
                n = relocate(code, t)
                code[i] := Call(n)
            }
            _ -> {}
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
    while w < code.len() {
        code[w] := Nop
        w += 1
    }
    live
}

-- Checksum.

fn mix(h: &mut u64, v: u64) {
    *h := (*h * 131 + v % 1000000007 + 1) % 1000000007
}

fn fault_code(f: Fault) -> u64 {
    match f {
        StackOverflow -> 1
        StackUnderflow -> 2
        BadJump -> 3
        BadSlot -> 4
        CallOverflow -> 5
        CallUnderflow -> 6
        OutOfSteps -> 7
    }
}

-- Returns (result, executed instructions). A fault is reported as 1000000 + its code.
fn record(h: &mut u64, code: &[Instr]) -> (u64, u64) {
    mut vm = new_vm()
    r = match run(&mut vm, code) {
        Done(v) -> v
        Failed(f, at) -> {
            mix(&mut *h, at_code(at))
            1000000 + fault_code(f)
        }
    }
    mix(&mut *h, r)
    mix(&mut *h, vm.steps)
    (r, vm.steps)
}

-- no casts: usize to u64 by counting
fn at_code(at: usize) -> u64 {
    mut n: u64 = 0
    mut i: usize = 0
    while i < at {
        n += 1
        i += 1
    }
    n
}

-- Runs the program, optimizes it in place, runs it again.
fn both(h: &mut u64, code: &mut [Instr]) {
    (r1, s1) = record(&mut *h, code)
    folds = fold(&mut *code)
    live = compact(&mut *code)
    (r2, s2) = record(&mut *h, code)
    mix(&mut *h, if r1 == r2 { 1 } else { 0 })
    mix(&mut *h, if s2 < s1 { 1 } else { 0 })
    mix(&mut *h, if folds > 0 { 1 } else { 0 })
    mix(&mut *h, if live < code.len() { 1 } else { 0 })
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
