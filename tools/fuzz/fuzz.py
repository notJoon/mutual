#!/usr/bin/env python3
"""Differential fuzzing of mutualc: random well-typed programs, run by the interpreter and as native
code at -O0 and -O2, with the LLVM verifier on the emitted IR. A metamorphic twin of each program
(generic types written out by hand, `GEN_MONO`) has to print the same value.

usage: fuzz.py --mutualc PATH [--seeds N] [--from S] [--jobs J] [--out DIR]
Exit status 1 when any program is a finding. Reduce one with
  reduce.py DIR/g<seed>.mt small.mt 'fuzz.py --mutualc PATH --judge "$1" | grep -q MISMATCH'

Verdicts: REJECT (checker refused: a generator or inference gap, not a finding), OK, TRAP_OK (both
sides trapped), and the findings INTERP_ERR, EMIT_ERR, VERIFY_FAIL, CLANG_FAIL, MISMATCH, META_DIFF.
"""
import argparse, os, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
FINDINGS = {"INTERP_ERR", "EMIT_ERR", "VERIFY_FAIL", "CLANG_FAIL", "MISMATCH", "META_DIFF"}


def sh(args, timeout=60, env=None):
    try:
        p = subprocess.run(args, capture_output=True, text=True, timeout=timeout, env=env)
        return p.returncode, p.stdout, p.stderr
    except subprocess.TimeoutExpired:
        return "timeout", "", ""


def judge(m, f, work):
    """(verdict, value-or-detail) for one program."""
    rc, out, err = sh([m, "check", f])
    if rc != 0:
        return "REJECT", (err + out).strip().splitlines()[:1]
    rc, ref, err = sh([m, "run", f])
    trap = rc != 0 and "DynamicTrapAbort" in err + ref
    if rc != 0 and not trap:
        return "INTERP_ERR", f"rc={rc} {(err + ref).strip()[:200]}"
    ref = "TRAP" if trap else ref.strip()
    rc, ir, err = sh([m, "emit-llvm", f, "--standalone"])
    if rc != 0:
        return "EMIT_ERR", err.strip()[:200]
    ll = os.path.join(work, "a.ll")
    open(ll, "w").write(ir)
    # The clang driver turns the verifier off for IR input; `-cc1` keeps it.
    rc, _, err = sh(["clang", "-cc1", "-Wno-override-module", "-emit-llvm-bc", "-o", "/dev/null", "-x", "ir", ll])
    if rc != 0:
        return "VERIFY_FAIL", err.strip()[:200]
    for opt in ("-O0", "-O2"):
        exe = os.path.join(work, "a" + opt)
        rc, _, err = sh(["clang", opt, "-Wno-override-module", "-x", "ir", ll, "-o", exe])
        if rc != 0:
            return "CLANG_FAIL", f"{opt} {err.strip()[:200]}"
        rc, out, _ = sh([exe], timeout=20)
        if trap and rc != 0 and rc != "timeout":
            continue
        if rc != 0 or out.strip() != ref:
            return "MISMATCH", f"interp={ref} {opt}={out.strip()} rc={rc}"
    return ("TRAP_OK" if trap else "OK"), ref


def one(args, seed):
    work = tempfile.mkdtemp(prefix=f"s{seed}-", dir=args.out)
    f = os.path.join(args.out, f"g{seed}.mt")
    open(f, "w").write(sh([sys.executable, os.path.join(HERE, "gen.py"), str(seed)])[1])
    v, d = judge(args.mutualc, f, work)
    if v == "OK" and not args.no_meta:
        twin = os.path.join(args.out, f"g{seed}_mono.mt")
        open(twin, "w").write(sh([sys.executable, os.path.join(HERE, "gen.py"), str(seed)], env={**os.environ, "GEN_MONO": "1"})[1])
        tv, td = judge(args.mutualc, twin, work)
        if tv == "OK" and td != d:
            return seed, "META_DIFF", f"generic={d} mono={td}"
        if tv in FINDINGS:
            return seed, tv, f"(mono twin) {td}"
    return seed, v, d


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--mutualc", required=True)
    ap.add_argument("--seeds", type=int, default=200)
    ap.add_argument("--from", dest="start", type=int, default=1)
    ap.add_argument("--jobs", type=int, default=os.cpu_count() or 4)
    ap.add_argument("--out", default=None)
    ap.add_argument("--no-meta", action="store_true")
    ap.add_argument("--judge", metavar="FILE", help="judge one existing program and print its verdict")
    args = ap.parse_args()
    args.mutualc = os.path.abspath(args.mutualc)
    if args.judge:
        v, d = judge(args.mutualc, args.judge, tempfile.mkdtemp())
        print(v, d)
        return 0
    args.out = os.path.abspath(args.out or tempfile.mkdtemp(prefix="mutual-fuzz-"))
    os.makedirs(args.out, exist_ok=True)
    counts, found = {}, []
    with ThreadPoolExecutor(args.jobs) as pool:
        for seed, v, d in pool.map(lambda s: one(args, s), range(args.start, args.start + args.seeds)):
            counts[v] = counts.get(v, 0) + 1
            if v in FINDINGS:
                found.append((seed, v, d))
                print(f"{v}\tg{seed}.mt\t{d}", flush=True)
    print("  ".join(f"{k}={n}" for k, n in sorted(counts.items())), f"(programs in {args.out})")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
