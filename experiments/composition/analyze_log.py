#!/usr/bin/env python3
"""Author error rate from try.sh logs: attempts per pair, first-try pass rate, per-feature
averages and the diagnostics behind failed attempts."""
import collections, os, re, sys

D = os.path.dirname(os.path.abspath(__file__))
LOG = os.path.join(D, "log")
feats = [l.split("\t")[0] for l in open(os.path.join(D, "features.txt"))]

def verdict(src, out):
    want = re.search(r"-- expect: (\S+)", src)
    want = want.group(1) if want else None
    codes = re.findall(r"error\[([a-z_]+)\]", out)
    m = re.search(r"^check: (.*)$", out, re.M)
    check = m.group(1).split() if m else []
    m = re.search(r"^run: (.*)$", out, re.M)
    run = m.group(1) if m else None
    if codes:
        return "front:" + codes[0], codes          # parse / resolve / sema rejection
    if check != ["OK"]:
        return "check:" + check[0], check         # borrow / init / linear rejection
    if run != want:
        return ("run:" + run) if run and not run.isdigit() and run not in ("true", "false") else "wrong_value", [run]
    return "PASS", []

pairs = {}
# --triples analyses the 3-feature programs; the default is the 2-feature pairs. `_bad` twins are not authored to pass.
width = 3 if "--triples" in sys.argv else 2
for pid in sorted(os.listdir(LOG)):
    if pid.startswith("_") or pid.endswith("_bad") or len(pid) != width:
        continue
    d = os.path.join(LOG, pid)
    n = len([f for f in os.listdir(d) if f.endswith(".mt")])
    if n == 0:
        continue
    seq = [verdict(open(f"{d}/{i}.mt").read(), open(f"{d}/{i}.out").read()) for i in range(1, n + 1)]
    pairs[pid] = seq

fail_kinds = collections.Counter()
for seq in pairs.values():
    for v, _ in seq:
        if v != "PASS":
            fail_kinds[v] += 1

tot = len(pairs)
first = sum(1 for s in pairs.values() if s and s[0][0] == "PASS")
passed = sum(1 for s in pairs.values() if s and s[-1][0] == "PASS")
att = sum(len(s) for s in pairs.values())
print(f"pairs={tot} passed={passed} first_try={first} ({first/tot:.0%}) attempts={att} mean={att/tot:.2f}")
print("\nfailed attempts by kind:")
for k, c in fail_kinds.most_common():
    print(f"  {c:3}  {k}")
print("\nper feature (programs containing it): first-try rate, mean attempts")
rows = []
for f in feats:
    ss = [s for p, s in pairs.items() if f in p]
    if ss:
        rows.append((f, sum(1 for s in ss if s[0][0] == "PASS") / len(ss), sum(len(s) for s in ss) / len(ss), len(ss)))
for f, r, m, k in sorted(rows, key=lambda x: x[2], reverse=True):
    print(f"  {f}  first={r:4.0%}  mean_attempts={m:.2f}  (n={k})")
print("\nhardest pairs:")
for p, s in sorted(pairs.items(), key=lambda x: -len(x[1]))[:12]:
    print(f"  {p:3} {len(s)}  " + " > ".join(v for v, _ in s))
if "--matrix" in sys.argv:
    print("\nattempts matrix")
    print("   " + "  ".join(feats))
    for a in feats:
        row = []
        for b in feats:
            p = a + b if feats.index(a) < feats.index(b) else b + a
            row.append(str(len(pairs[p])) if p in pairs else ".")
        print(f"{a}  " + "  ".join(row))
