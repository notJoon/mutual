#!/usr/bin/env python3
"""Token cost of the pair programs in mutual and in Rust.

Same lexical tokenizer for both languages (identifiers, numbers, operators, punctuation;
comments and whitespace dropped). Tokens are also attributed to annotation categories:
  sig     types in function signatures (params and return)
  local   type annotations on local bindings
  bound   generic parameter lists and where-clauses
  origin  `from` clauses (mutual) / lifetime tokens (Rust)
  borrow  `&`, `&mut`, `&out`, unary `*`
  mut     `mut` keyword
  punct   `;` statement terminators (Rust) — mutual uses newlines
Usage: tokens.py            (prints per-feature and total tables)
"""
import collections, os, re, sys

D = os.path.dirname(os.path.abspath(__file__))
OPS = ["->", "=>", ":=", "==", "!=", "<=", ">=", "+%", "-%", "*%", "+|", "-|", "&&", "||", "::", "..", "+=", "-=", "*="]
TOK = re.compile(r"\n|'[A-Za-z_]\w*(?!')|[A-Za-z_]\w*|\d+|" + "|".join(re.escape(o) for o in OPS) + r"|\S")

def lex(src, comment):
    src = re.sub(re.escape(comment) + r".*", "", src)
    if comment == "//":  # the Rust harness `fn main() { println!(...) }` is not part of the program
        src = re.sub(r"fn main\(\)\s*\{\s*println!\(.*?\);\s*\}", "", src, flags=re.S)
    return [x for x in TOK.findall(src) if x.strip() or x == "\n"]

def skip_group(t, i, open_, close):
    depth = 0
    while i < len(t):
        if t[i] == open_:
            depth += 1
        elif t[i] == close:
            depth -= 1
            if depth == 0:
                return i
        i += 1
    return i

def attribute(t, rust):
    cat = ["code"] * len(t)
    i = 0
    while i < len(t):
        x = t[i]
        if x == "fn" and i + 1 < len(t) and re.match(r"[A-Za-z_]", t[i + 1]):
            j = i + 2
            if j < len(t) and t[j] == "<":  # generic params
                k = skip_group(t, j, "<", ">")
                for m in range(j, k + 1):
                    cat[m] = "bound"
                j = k + 1
            if j < len(t) and t[j] == "(":
                k = skip_group(t, j, "(", ")")
                depth, in_ty = 0, False
                for m in range(j + 1, k):
                    if t[m] in "([<":
                        depth += 1
                    elif t[m] in ")]>":
                        depth -= 1
                    if depth == 0 and t[m] == ",":
                        in_ty = False
                    elif depth == 0 and t[m] == ":" and not in_ty:
                        in_ty = True
                        cat[m] = "sig"
                    elif in_ty:
                        cat[m] = "sig"
                j = k + 1
            if j < len(t) and t[j] == "->":
                while j < len(t) and t[j] not in ("=", "{", "from", "where"):
                    cat[j] = "sig"
                    j += 1
            if j < len(t) and t[j] == "from":
                while j < len(t) and t[j] not in ("=", "{", "where"):
                    cat[j] = "origin"
                    j += 1
            if j < len(t) and t[j] == "where":
                while j < len(t) and t[j] not in ("=", "{"):
                    cat[j] = "bound"
                    j += 1
            i = j
            continue
        i += 1
    # local annotations: `name : Type =` (mutual) or `let [mut] name : Type =` (Rust), outside signatures
    depth = 0
    for i in range(1, len(t) - 1):
        depth += t[i] in "([" and 1 or 0
        depth -= t[i] in ")]" and 1 or 0
        if rust:  # Rust struct fields also look like `name: T` at line start; only `let` binds a local
            start = t[i - 2] == "let" or (t[i - 2] == "mut" and t[i - 3] == "let")
        else:
            start = t[i - 2] in ("\n", "{", ";") or (t[i - 2] == "mut" and t[i - 3] in ("\n", "{"))
        if t[i] == ":" and depth == 0 and cat[i] == "code" and re.match(r"[a-z_]\w*$", t[i - 1]) and start:
            j = i
            while j < len(t) and t[j] not in ("=", ";", "\n"):
                if cat[j] == "code":
                    cat[j] = "local"
                j += 1
    for i, x in enumerate(t):
        if rust and x.startswith("'"):
            cat[i] = "origin"
        elif cat[i] != "code":
            continue
        elif x == "mut":
            cat[i] = "mut"
        elif x == "out":
            cat[i] = "borrow"
        elif x == "&" or (x == "*" and (i == 0 or t[i - 1] in ("\n", "(", ",", "=", ":=", "{", "+", "-", "return", "->", "if", "else", "!", "==", "<", ">", "&&", "||", "and", "or", "not"))):
            cat[i] = "borrow"
        elif rust and x == ";":
            cat[i] = "punct"
    return cat

def measure(path, rust):
    src = open(path).read()
    t = lex(src, "//" if rust else "--")
    c = collections.Counter(k for x, k in zip(t, attribute(t, rust)) if x != "\n")
    c["total"] = sum(1 for x in t if x != "\n")
    return c

def main():
    feats = [l.split("\t")[0] for l in open(os.path.join(D, "features.txt"))]
    mt = {f[:-3]: measure(os.path.join(D, "pairs", f), False) for f in os.listdir(os.path.join(D, "pairs")) if f.endswith(".mt")}
    rdir = os.path.join(D, "rust")
    rs = {f[:-3]: measure(os.path.join(rdir, f), True) for f in os.listdir(rdir) if f.endswith(".rs")} if os.path.isdir(rdir) else {}
    both = sorted(set(mt) & set(rs))
    cats = ["total", "code", "sig", "local", "bound", "origin", "borrow", "mut", "punct"]
    def row(name, ks, src):
        n = len(ks) or 1
        return f"{name:6}" + "".join(f"{sum(src[k][c] for k in ks)/n:8.1f}" for c in cats)
    print(f"programs: mutual={len(mt)} rust={len(rs)} paired={len(both)}")
    print("mean tokens per program\n      " + "".join(f"{c:>8}" for c in cats))
    print(row("mt", both or sorted(mt), mt))
    if both:
        print(row("rs", both, rs))
    print("\nper feature: mutual / rust total tokens, ratio, mutual annotation share (sig+local+bound+origin+borrow+mut)")
    for f in feats:
        ks = [k for k in (both or mt) if f in k]
        a = sum(mt[k]["total"] for k in ks) / len(ks)
        ann = sum(sum(mt[k][c] for c in ("sig", "local", "bound", "origin", "borrow", "mut")) for k in ks) / len(ks)
        if both:
            b = sum(rs[k]["total"] for k in ks) / len(ks)
            print(f"  {f}  {a:6.1f} / {b:6.1f}  {a/b:5.2f}  ann={ann/a:4.0%}")
        else:
            print(f"  {f}  {a:6.1f}  ann={ann/a:4.0%}")
    if both:
        ratios = sorted((mt[k]["total"] / rs[k]["total"], k) for k in both)
        print("\nlowest mt/rs:", " ".join(f"{k}={r:.2f}" for r, k in ratios[:6]))
        print("highest mt/rs:", " ".join(f"{k}={r:.2f}" for r, k in ratios[-6:]))

if __name__ == "__main__":
    main()
