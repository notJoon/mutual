#!/usr/bin/env python3
"""Mutation study: checker verdict vs the dynamic oracle.

Every accepted pair program is mutated by deleting, duplicating or swapping statement lines.
Each mutant is classified by where it is stopped:
  front  rejected by parse / resolve / type checking
  check  rejected by the borrow / init / linear checker
  ok     accepted
and by what the oracle observes when it runs (check errors downgraded):
  same   same value as the original      diff   different value
  unsafe dynamic alias / use-after-free / uninit read / linear leak
  trap   overflow or panic abort          other  fuel, unsupported operation
Usage: mutate.py <mutualc> [out.tsv]
"""
import collections, concurrent.futures as cf, os, re, subprocess, sys, tempfile

D = os.path.dirname(os.path.abspath(__file__))
UNSAFE = {"DynamicAliasViolation", "DynamicUseAfterFree", "DynamicUninitializedRead", "DynamicLinearLeak"}

def stmt_lines(lines):
    """Indices of lines that are a whole statement inside a block body."""
    out = []
    for i, l in enumerate(lines):
        s = l.strip()
        if not l.startswith("    ") or not s or s.startswith("--"):
            continue
        if s.endswith("{") or s.startswith("}") or s.endswith("}") and "{" not in s:
            continue
        if s.endswith("->") or s.endswith(","):
            continue
        out.append(i)
    return out

def mutants(src):
    lines = src.split("\n")
    idx = stmt_lines(lines)
    for i in idx:
        yield f"del{i+1}", "\n".join(lines[:i] + lines[i+1:])
        yield f"dup{i+1}", "\n".join(lines[:i+1] + [lines[i]] + lines[i+1:])
    for a, b in zip(idx, idx[1:]):
        if b == a + 1 and len(lines[a]) - len(lines[a].lstrip()) == len(lines[b]) - len(lines[b].lstrip()):
            m = lines[:]
            m[a], m[b] = m[b], m[a]
            yield f"swap{a+1}", "\n".join(m)

def oracle(m, src):
    with tempfile.NamedTemporaryFile("w", suffix=".mt", delete=False) as f:
        f.write(src)
    try:
        p = subprocess.run([m, "oracle", f.name], capture_output=True, text=True, timeout=30)
        out = p.stdout + p.stderr
    except subprocess.TimeoutExpired:
        out = "run: Timeout"
    finally:
        os.unlink(f.name)
    codes = re.findall(r"error\[([a-z_]+)\]", out)
    if codes:
        return "front", codes[0], None
    ckm, runm = re.search(r"^check: (.*)$", out, re.M), re.search(r"^run: (.*)$", out, re.M)
    if not ckm or not runm:  # the compiler itself crashed or hung
        return "crash", (out.strip().splitlines() or ["no output"])[0][:60].replace("\t", " "), None
    ck, run = ckm.group(1).split(), runm.group(1)
    return ("ok" if ck == ["OK"] else "check"), ck[0], run

def runclass(run, base):
    if run is None:
        return "-"
    if run in UNSAFE:
        return "unsafe"
    if run == "DynamicTrapAbort":
        return "trap"
    if run == base:
        return "same"
    if re.fullmatch(r"\d+|true|false|\(\)", run):
        return "diff"
    return "other"

def main():
    m = sys.argv[1]
    out = sys.argv[2] if len(sys.argv) > 2 else os.path.join(D, "mutants.tsv")
    progs = sorted(f for f in os.listdir(os.path.join(D, "pairs")) if f.endswith(".mt"))
    jobs = []
    for p in progs:
        src = open(os.path.join(D, "pairs", p)).read()
        base = oracle(m, src)
        if base[0] != "ok":
            print(f"skip {p}: original not accepted ({base})")
            continue
        for name, ms in mutants(src):
            jobs.append((p[:-3], name, base[2], ms))
    print(f"{len(jobs)} mutants from {len(progs)} programs", flush=True)
    rows = []
    with cf.ThreadPoolExecutor(os.cpu_count()) as ex:
        for (pid, name, base, ms), (stage, code, run) in zip(jobs, ex.map(lambda j: oracle(m, j[3]), jobs)):
            rows.append((pid, name, stage, code, run or "-", runclass(run, base)))
    with open(out, "w") as f:
        f.write("pair\tmutant\tstage\tcode\trun\trunclass\n")
        for r in rows:
            f.write("\t".join(r) + "\n")
    os.makedirs(os.path.join(D, "mutants"), exist_ok=True)
    # keep the interesting mutants (accepted yet unsafe; rejected yet safe) as files
    for (pid, name, base, ms), r in zip(jobs, rows):
        if r[2] == "crash" or (r[2] == "ok" and r[5] == "unsafe") or (r[2] == "check" and r[5] in ("same", "diff")):
            open(os.path.join(D, "mutants", f"{pid}_{name}_{r[2]}_{r[5]}.mt"), "w").write(ms)
    c = collections.Counter((r[2], r[5]) for r in rows)
    print("stage x run:")
    for k, v in sorted(c.items()):
        print(f"  {k[0]:6} {k[1]:7} {v}")

if __name__ == "__main__":
    main()
