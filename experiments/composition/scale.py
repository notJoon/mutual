#!/usr/bin/env python3
"""Compile-time scaling per feature combination.

Each generator builds a program of size n that passes `mutualc check`. We time `check` for
growing n and fit the log-log slope (1 = linear, 2 = quadratic, ...).
Usage: scale.py <mutualc> [name ...]
"""
import math, os, subprocess, sys, tempfile, time

def straight(n):  # baseline: n scalar statements
    body = "\n".join(f"    x{i} = x{i-1} + 1" for i in range(1, n))
    return f"fn main() -> u32 {{\n    x0: u32 = 0\n{body}\n    x{n-1}\n}}\n"

def live_borrows(n):  # n shared borrows alive at once (origin sets grow with n)
    decl = "\n".join(f"    v{i}: u32 = {i}" for i in range(n))
    refs = "\n".join(f"    r{i} = &v{i}" for i in range(n))
    s = " + ".join(f"*r{i}" for i in range(n))
    return f"fn main() -> u32 {{\n{decl}\n{refs}\n    {s}\n}}\n"

def field_borrows(n):  # n disjoint &mut field borrows of one struct, all live (P)
    fields = ", ".join(f"f{i}: u32" for i in range(n))
    init = ", ".join(f"f{i}: {i}" for i in range(n))
    refs = "\n".join(f"    r{i} = &mut s.f{i}" for i in range(n))
    upd = "\n".join(f"    *r{i} := *r{i} + 1" for i in range(n))
    return f"struct S {{ {fields} }}\nfn main() -> u32 {{\n    mut s = S({init})\n{refs}\n{upd}\n    s.f0\n}}\n"

def call_chain(n):  # n private functions, each returning a view through the next (V + summaries)
    fns = ["fn g0(a: &u32, b: &u32) -> &u32 = a"]
    fns += [f"fn g{i}(a: &u32, b: &u32) -> &u32 = g{i-1}(b, a)" for i in range(1, n)]
    return "\n".join(fns) + f"\nfn main() -> u32 {{\n    x: u32 = 1\n    y: u32 = 2\n    *g{n-1}(&x, &y)\n}}\n"

def nested_fields(n):  # struct nested n deep, view returned from the innermost field (field paths)
    ts = ["struct N0 { v: u32 }"] + [f"struct N{i} {{ inner: N{i-1}, pad: u32 }}" for i in range(1, n)]
    path = ".inner" * (n - 1)
    val = "N0(v: 7)"
    for i in range(1, n):
        val = f"N{i}(inner: {val}, pad: 0)"
    return "\n".join(ts) + f"\nfn deep(h: &N{n-1}) -> &u32 = &h{path}.v\nfn main() -> u32 {{\n    h = {val}\n    *deep(&h)\n}}\n"

def branch_reborrows(n):  # n sequential if/else reborrows of one &mut (loan derivation fixpoint)
    steps = "\n".join(f"    r{i} = if c {{ &mut *r{i-1} }} else {{ &mut *r{i-1} }}" for i in range(1, n))
    return f"fn f(p: &mut u32, c: bool) -> u32 {{\n    r0 = &mut *p\n{steps}\n    *r{n-1} := 1\n    *p\n}}\nfn main() -> u32 {{\n    mut x: u32 = 0\n    f(&mut x, true)\n}}\n"

def generic_inst(n):  # one generic fn instantiated at n distinct struct types (G, mono)
    ts = "\n".join(f"struct T{i} {{ v: u32 }}" for i in range(n))
    calls = " + ".join(f"id(T{i}(v: 1)).v" for i in range(n))
    return f"{ts}\nfn id<t>(x: t) -> t = x\nfn main() -> u32 = {calls}\n"

def enum_match(n):  # match over an n-variant enum (E, exhaustiveness)
    vs = ", ".join(f"V{i}(u32)" for i in range(n))
    arms = "\n".join(f"    V{i}(x) -> x + {i}" for i in range(n))
    return f"enum E {{ {vs} }}\nfn f(e: E) -> u32 = match e {{\n{arms}\n}}\nfn main() -> u32 = f(V0(1))\n"

def linear_tokens(n):  # n linear values, each consumed once (L)
    mk = "\n".join(f"    t{i} = Tok(v: {i})" for i in range(n))
    eat = " + ".join(f"eat(t{i})" for i in range(n))
    return f"linear struct Tok {{ v: u32 }}\nfn eat(t: Tok) -> u32 {{\n    Tok(v: v) = t\n    v\n}}\nfn main() -> u32 {{\n{mk}\n    {eat}\n}}\n"

def loop_borrows(n):  # n while loops in sequence, each updating through a &mut (W + M)
    loops = "\n".join(f"    i := 0\n    while i < 2 {{\n        *r := *r + {k}\n        i := i + 1\n    }}" for k in range(n))
    return f"fn f(r: &mut u32) {{\n    mut i: u32 = 0\n{loops}\n}}\nfn main() -> u32 {{\n    mut x: u32 = 0\n    f(&mut x)\n    x\n}}\n"

def nested_loops(n):  # loops nested n deep around one borrow (W fixpoint depth)
    open_ = "".join(f"{'    '*(k+1)}mut i{k}: u32 = 0\n{'    '*(k+1)}while i{k} < 1 {{\n" for k in range(n))
    close = "".join(f"{'    '*(k+2)}i{k} := i{k} + 1\n{'    '*(k+1)}}}\n" for k in reversed(range(n)))
    return f"fn main() -> u32 {{\n    mut x: u32 = 0\n    r = &mut x\n{open_}{'    '*(n+1)}*r := *r + 1\n{close}    x\n}}\n"

def tuple_destructure(n):  # n-element tuple destructured (U)
    t = ", ".join(str(i) for i in range(n))
    p = ", ".join(f"a{i}" for i in range(n))
    return f"fn main() -> u32 {{\n    t: ({', '.join(['u32']*n)}) = ({t})\n    ({p}) = t\n    a{n-1}\n}}\n"

def trait_instances(n):  # n types each with an instance of one trait, all called (T)
    ts = "\n".join(f"struct T{i} {{ v: u32 }}\ninstance Get for T{i} {{ fn get(&self) -> u32 {{ self.v }} }}" for i in range(n))
    calls = " + ".join(f"T{i}(v: 1).get()" for i in range(n))
    return f"trait Get {{ fn get(&self) -> u32 }}\n{ts}\nfn main() -> u32 = {calls}\n"

GENS = [straight, live_borrows, field_borrows, call_chain, nested_fields, branch_reborrows,
        generic_inst, enum_match, linear_tokens, loop_borrows, nested_loops, tuple_destructure,
        trait_instances]
SIZES = [8, 16, 32, 64, 128, 256, 512]
BUDGET = 20.0  # seconds per single compile before we stop growing n

def run(m, src):
    with tempfile.NamedTemporaryFile("w", suffix=".mt", delete=False) as f:
        f.write(src)
    try:
        best, ok = math.inf, True
        for _ in range(3):
            t = time.perf_counter()
            p = subprocess.run([m, "check", f.name], capture_output=True, text=True, timeout=120)
            best = min(best, time.perf_counter() - t)
            ok = p.returncode == 0
            if not ok or best > 2:
                break
        return best, ok, (p.stdout + p.stderr).strip().splitlines()[:2]
    except subprocess.TimeoutExpired:
        return math.inf, False, ["timeout"]
    finally:
        os.unlink(f.name)

def main():
    m = sys.argv[1]
    names = sys.argv[2:]
    for g in GENS:
        if names and g.__name__ not in names:
            continue
        pts = []
        for n in SIZES:
            t, ok, msg = run(m, g(n))
            if not ok:
                print(f"{g.__name__:18} n={n}: FAIL {msg}")
                break
            pts.append((n, t))
            if t > BUDGET:
                break
        cells = " ".join(f"{n}:{t*1000:.0f}ms" for n, t in pts)
        # slope over the upper half of the points, where startup cost no longer dominates
        hi = [p for p in pts if p[1] > 0.02] or pts
        slope = (math.log(hi[-1][1]) - math.log(hi[0][1])) / (math.log(hi[-1][0]) - math.log(hi[0][0])) if len(hi) > 1 else float("nan")
        print(f"{g.__name__:18} slope={slope:4.2f}  {cells}", flush=True)

if __name__ == "__main__":
    main()
