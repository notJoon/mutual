#!/usr/bin/env python3
"""Line-level delta reducer for mutual programs.
usage: reduce.py in.mt out.mt 'predicate-cmd'   (predicate gets the candidate path as $1; exit 0 = still interesting)
Passes: ddmin over lines, then drop hash terms `*% K +% h_X(&v)`, then shrink int literals; repeat to fixpoint.
"""
import re, subprocess, sys, os, tempfile

src, dst, pred = sys.argv[1], sys.argv[2], sys.argv[3]
tmp = tempfile.mkdtemp(dir=os.environ.get("TMPDIR"))
calls = 0


def ok(text):
    global calls
    calls += 1
    p = os.path.join(tmp, f"c{calls}.mt")
    open(p, "w").write(text)
    try:
        return subprocess.run(["bash", "-c", pred + ' "$1"', "_", p], capture_output=True, timeout=120).returncode == 0
    except subprocess.TimeoutExpired:
        return False


def ddmin(lines):
    n = 2
    while len(lines) >= 2:
        chunk = max(1, len(lines) // n)
        removed = False
        for i in range(0, len(lines), chunk):
            cand = lines[:i] + lines[i + chunk:]
            if cand and ok("\n".join(cand) + "\n"):
                lines, n, removed = cand, max(n - 1, 2), True
                break
        if not removed:
            if chunk == 1:
                break
            n = min(len(lines), n * 2)
    return lines


def regex_pass(text, pat, repl):
    i = 0
    while True:
        ms = list(re.finditer(pat, text))
        if i >= len(ms):
            return text
        m = ms[i]
        cand = text[:m.start()] + (repl(m) if callable(repl) else repl) + text[m.end():]
        if cand != text and ok(cand):
            text = cand
        else:
            i += 1


text = open(src).read()
assert ok(text), "input is not interesting"
while True:
    before = text
    items, cur = [], []
    for l in text.splitlines():
        if cur and l and not l[0].isspace() and l != "}":
            items.append("\n".join(cur)); cur = []
        cur.append(l)
    items.append("\n".join(cur))
    text = "\n".join(ddmin(items)) + "\n"
    text = "\n".join(ddmin(text.splitlines())) + "\n"
    text = regex_pass(text, r" \*% 1000003 \+% h_\w+\(&\w+\)", "")
    text = regex_pass(text, r"(?<![\w.])-?\d{3,}", "1")
    text = regex_pass(text, r"\(if [^{}]* \{ ([\w.*]+) \} else \{ ([\w.*]+) \}\)", lambda m: m.group(1))
    if text == before:
        break
open(dst, "w").write(text)
print(f"{len(open(src).read().splitlines())} -> {len(text.splitlines())} lines, {calls} predicate calls")
