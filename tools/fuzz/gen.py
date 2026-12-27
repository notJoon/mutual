#!/usr/bin/env python3
"""Type-directed random generator of well-typed mutual programs.
usage: gen.py SEED [--become-diffsig] > f.mt
main returns a u64 hash of every local, read field by field, so layout/codegen errors show up.
"""
import random, sys, os

INTS = [(8, False), (16, False), (32, False), (64, False), (8, True), (16, True), (32, True), (64, True)]
CHARS = "abxz"


def iname(b, s):
    return ("i" if s else "u") + str(b)


class G:
    def __init__(self, seed, diffsig=False):
        self.r = random.Random(seed)
        self.diffsig = diffsig
        self.n = 0
        self.structs = []  # (name, nparams, [(field, tmpl)], copy)
        self.enums = []  # (name, nparams, [(vname, [tmpl])])
        self.out_types = []
        self.fns = []  # emitted helper fn text
        self.hfns = {}  # type -> hash fn name
        self.helpers = []  # (name, [param types], ret type) callable helpers
        self.used_lib = set()
        self.getters = {}
        self.mono = bool(os.environ.get("GEN_MONO"))
        self.mono_defs = {}
        self.insts = {}
        self.cl_depth = 0
        self.no_closures = bool(os.environ.get("GEN_NO_CLOSURE"))

    def fresh(self, p="v"):
        self.n += 1
        return f"{p}{self.n}"

    # ---------- types ----------
    def scalar(self):
        r = self.r.random()
        if r < 0.8:
            return ("int",) + self.r.choice(INTS)
        return ("bool",) if r < 0.92 else ("char",)

    def ctype(self, d=0, allow_named=True):
        """A Copy type."""
        r = self.r.random()
        if d >= 2 or r < 0.45:
            return self.scalar()
        if r < 0.58:
            return ("tup", tuple(self.ctype(d + 1) for _ in range(self.r.randint(2, 3))))
        if r < 0.7:
            return ("arr", self.ctype(d + 1), self.r.randint(1, 4))
        if allow_named and (self.structs or self.enums) and r < 0.95:
            cands = [("st", s) for s in self.structs if s[3]] + [("en", e) for e in self.enums]
            if cands:
                k, td = self.r.choice(cands)
                args = tuple(self.ctype(d + 1, allow_named=True) for _ in range(td[1]))
                return (k, td[0], args)
        return self.scalar()

    def tmpl(self, nparams, d=0):
        """Field template; ('tp',) stands for the single type parameter."""
        r = self.r.random()
        if nparams and r < 0.35:
            return ("tp",)
        if nparams and r < 0.6 and not os.environ.get("GEN_NO_NESTED"):
            k = self.r.random()
            if k < 0.4:
                return ("arr", ("tp",), self.r.randint(1, 3))
            if k < 0.7:
                return ("tup", (("tp",), self.scalar()))
            cands = [s for s in self.structs if s[3] and s[1]] + [e for e in self.enums if e[1]]
            if cands:
                td = self.r.choice(cands)
                return ("st" if td in self.structs else "en", td[0], (("tp",),))
            return ("arr", ("tp",), 2)
        return self.ctype(d + 1)

    def subst(self, t, args):
        if t[0] == "tp":
            return args[0]
        if t[0] == "tup":
            return ("tup", tuple(self.subst(x, args) for x in t[1]))
        if t[0] == "arr":
            return ("arr", self.subst(t[1], args), t[2])
        if t[0] in ("st", "en"):
            return (t[0], t[1], tuple(self.subst(x, args) for x in t[2]))
        if t[0] == "box":
            return ("box", self.subst(t[1], args))
        return t

    def ts(self, t):
        k = t[0]
        if k == "int":
            return iname(t[1], t[2])
        if k == "bool":
            return "bool"
        if k == "char":
            return "char"
        if k == "tp":
            return "t"
        if k == "tup":
            return "(" + ", ".join(self.ts(x) for x in t[1]) + ")"
        if k == "arr":
            return f"[{self.ts(t[1])}; {t[2]}]"
        if k in ("st", "en"):
            if self.mono and t[2]:
                return self.mono_def(t)
            return t[1] + (("<" + ", ".join(self.ts(x) for x in t[2]) + ">") if t[2] else "")
        if k == "box":
            return f"Box<{self.ts(t[1])}>"
        raise ValueError(t)

    def mangle(self, t):
        return "".join(c if c.isalnum() else "_" for c in self.ts(t))

    def sdef(self, name):
        return next(s for s in self.structs if s[0] == name)

    def edef(self, name):
        return next(e for e in self.enums if e[0] == name)

    def is_copy(self, t):
        if t[0] == "box":
            return False
        if t[0] == "st":
            return self.sdef(t[1])[3] and all(self.is_copy(a) for a in t[2])
        if t[0] == "tup":
            return all(self.is_copy(x) for x in t[1])
        if t[0] == "arr":
            return self.is_copy(t[1])
        return True

    def gen_typedefs(self):
        for _ in range(self.r.randint(1, 4)):
            np = 1 if self.r.random() < 0.6 else 0
            if self.r.random() < 0.6:
                name = f"S{len(self.structs)}"
                fields = [(f"f{i}", self.tmpl(np)) for i in range(self.r.randint(1, 4))]
                copy = True
                if not np and self.r.random() < 0.3:
                    fields.append((f"f{len(fields)}", ("box", self.ctype(1))))
                    copy = False
                self.structs.append((name, np, fields, copy))
                hdr = ("copy " if copy else "") + f"type {name}" + ("<t: Copy>" if np else "")
                self.out_types.append(hdr + "(" + ", ".join(f"{f}: {self.ts(t)}" for f, t in fields) + ")")
            else:
                name = f"E{len(self.enums)}"
                vs = []
                for i in range(self.r.randint(1, 3)):
                    vs.append((f"{name}V{i}", [self.tmpl(np) for _ in range(self.r.randint(0, 3))]))
                self.enums.append((name, np, vs))
                hdr = f"copy type {name}" + ("<t: Copy>" if np else "")
                self.out_types.append(hdr + " = " + " | ".join(v + (("(" + ", ".join(self.ts(t) for t in fs) + ")") if fs else "") for v, fs in vs))

    def fields_of(self, t):
        td = self.sdef(t[1])
        return [(f, self.subst(ft, t[2])) for f, ft in td[2]]

    def variants_of(self, t):
        td = self.edef(t[1])
        sfx = ("__" + self.mangle(t)) if self.mono and t[2] else ""
        return [(v + sfx, [self.subst(ft, t[2]) for ft in fs]) for v, fs in td[2]]

    def mono_def(self, t):
        """Metamorphic mode: a hand-monomorphised copy of a generic type instance."""
        name = "M_" + "".join(c if c.isalnum() else "_" for c in t[1] + "<" + ",".join(self.ts(x) for x in t[2]) + ">")
        if name not in self.mono_defs:
            self.mono_defs[name] = None
            if t[0] == "st":
                td = self.sdef(t[1])
                body = "(" + ", ".join(f"{f}: {self.ts(ft)}" for f, ft in self.fields_of(t)) + ")"
                self.mono_defs[name] = ("copy " if td[3] else "") + f"type {name}{body}"
            else:
                self.mono_defs[name] = f"copy type {name} = " + " | ".join(
                    v + (("(" + ", ".join(self.ts(x) for x in fs) + ")") if fs else "") for v, fs in self.variants_of(t))
        return name

    def generic_def(self, t):
        return t[0] in ("st", "en") and len(t[2]) > 0

    # ---------- hashing ----------
    def h(self, t):
        """Name of `fn hX(v: &T) -> u64`."""
        key = self.ts(t)
        if key in self.hfns:
            return self.hfns[key]
        name = "h_" + self.mangle(t)
        self.hfns[key] = name
        k = t[0]
        if k == "int":
            body = "*v" if t[1:] == (64, False) else "wrap(*v)"
        elif k == "bool":
            body = "if *v { 3 } else { 5 }"
        elif k == "char":
            body = "match *v { " + "; ".join(f"'{c}' -> {i + 11}" for i, c in enumerate(CHARS)) + "; _ -> 99 }"
        elif k == "tup":
            ns = [f"e{i}" for i in range(len(t[1]))]
            acc = "7"
            for nm, et in zip(ns, t[1]):
                acc = f"({acc} *% 31 +% {self.h(et)}(&{nm}))"
            body = "{ (" + ", ".join(ns) + ") = *v; " + acc + " }"
        elif k == "arr":
            acc = "13"
            for i in range(t[2]):
                acc = f"({acc} *% 31 +% {self.h(t[1])}(&v[{i}]))"
            body = acc
        elif k == "st":
            acc = "17"
            for f, ft in self.fields_of(t):
                acc = f"({acc} *% 31 +% {self.h(ft)}(&v.{f}))"
            body = acc
        elif k == "en":
            arms = []
            for i, (vn, fts) in enumerate(self.variants_of(t)):
                ns = [f"p{j}" for j in range(len(fts))]
                acc = str(100 + i)
                for nm, ft in zip(ns, fts):
                    acc = f"({acc} *% 31 +% {self.h(ft)}(&{nm}))"
                arms.append(vn + (("(" + ", ".join(ns) + ")") if ns else "") + " -> " + acc)
            body = "match *v { " + "; ".join(arms) + " }"
        elif k == "box":
            body = f"{self.h(t[1])}(&**v)"
        self.fns.append(f"fn {name}(v: &{self.ts(t)}) -> u64 = {body}")
        return name

    # ---------- expressions ----------
    def lit(self, t):
        k = t[0]
        if k == "bool":
            return self.r.choice(["true", "false"])
        if k == "char":
            return f"'{self.r.choice(CHARS)}'"
        b, s = t[1], t[2]
        lo, hi = (-(1 << (b - 1)), (1 << (b - 1)) - 1) if s else (0, (1 << b) - 1)
        v = self.r.choice([0, 1, 2, 7, lo, hi, hi - 1, lo + 1, self.r.randint(lo, hi), self.r.randint(0, 100)])
        return str(v)

    def vars_of(self, env, t):
        return [n for n, vt in env if vt == t]

    def places(self, env, t, d=0):
        """Readable places of type t built by projection from variables."""
        out = []
        for n, vt in env:
            out += self._proj(n, vt, t, 0)
        return out

    def _proj(self, p, vt, t, d):
        res = [p] if vt == t else []
        if d > 2:
            return res
        if vt[0] == "st":
            for f, ft in self.fields_of(vt):
                if ft[0] == "box":
                    if ft[1] == t:
                        res.append(f"*{p}.{f}")
                    res += [x for x in self._proj(f"{p}.{f}", ft[1], t, d + 1) if x != f"{p}.{f}"]
                else:
                    res += self._proj(f"{p}.{f}", ft, t, d + 1)
        elif vt[0] == "arr":
            for i in range(vt[2]):
                res += self._proj(f"{p}[{i}]", vt[1], t, d + 1)
        elif vt[0] == "box":
            if vt[1] == t:
                res.append(f"*{p}")
            if vt[1][0] == "st":
                res += [x for x in self._proj(p, vt[1], t, d + 1) if x != p]
        return res

    def hoist(self, pre, t, e):
        n = self.fresh("h")
        pre.append(f"{n}: {self.ts(t)} = {e}")
        return n

    def expr(self, t, env, pre, d=0):
        r = self.r.random()
        if t[0] == "box":
            return f"box({self.hoist(pre, t[1], self.expr(t[1], env, pre, d + 1))})"
        if not self.is_copy(t):
            return self.ctor_st(t, env, pre, d)
        pl = self.places(env, t)
        if pl and r < 0.35:
            return self.r.choice(pl)
        if d >= 3 or r < 0.45:
            return self.leaf(t, env, pre)
        k = t[0]
        if r < 0.55:
            c = self.cond(env, pre, d + 1)
            return f"(if {c} {{ {self.sub(t, env, pre, d)} }} else {{ {self.sub(t, env, pre, d)} }})"
        if r < 0.62:
            e = self.match_expr(t, env, pre, d)
            if e:
                return e
        if r < 0.7:
            e = self.call(t, env, pre, d)
            if e:
                return e
        if r < 0.78 and not self.no_closures and self.cl_depth < 2:
            return self.closure_expr(t, env, pre, d)
        if k == "int":
            return self.int_expr(t, env, pre, d)
        if k == "bool":
            return self.cond(env, pre, d)
        if k == "tup":
            return "(" + ", ".join(self.sub(x, env, pre, d) for x in t[1]) + ")"
        if k == "arr":
            if self.r.random() < 0.2:
                return f"[{self.lit(t[1]) if t[1][0] in ('int', 'bool', 'char') else self.sub(t[1], env, pre, d)}; {t[2]}]"
            return "[" + ", ".join(self.sub(t[1], env, pre, d) for _ in range(t[2])) + "]"
        if k == "st":
            return self.ctor_st(t, env, pre, d)
        if k == "en":
            return self.ctor_en(t, env, pre, d)
        return self.leaf(t, env, pre)

    def sub(self, t, env, pre, d):
        e = self.expr(t, env, pre, d + 1)
        if t[0] in ("int", "bool", "char") or e.replace("_", "").replace(".", "").replace("*", "").isalnum():
            return e
        if not self.is_copy(t):
            return e
        return self.hoist(pre, t, e)

    def arg_for_generic(self, ft, env, pre, d):
        """Generic constructor arguments: compound values go through a typed local (checker inference gap)."""
        e = self.expr(ft, env, pre, d + 1)
        if ft[0] in ("int", "bool", "char"):
            return e
        return self.hoist(pre, ft, e)

    def ctor_st(self, t, env, pre, d):
        g = self.generic_def(t)
        args = []
        for f, ft in self.fields_of(t):
            if ft[0] == "box":
                args.append(f"{f}: box({self.hoist(pre, ft[1], self.expr(ft[1], env, pre, d + 1))})")
            else:
                args.append(f"{f}: " + (self.arg_for_generic(ft, env, pre, d) if g else self.sub(ft, env, pre, d)))
        cname = self.mono_def(t) if self.mono and t[2] else t[1]
        return f"{cname}(" + ", ".join(args) + ")"

    def ctor_en(self, t, env, pre, d):
        g = self.generic_def(t)
        vn, fts = self.r.choice(self.variants_of(t))
        if not fts:
            return vn if not g else self.hoist(pre, t, vn)
        args = [(self.arg_for_generic(ft, env, pre, d) if g else self.sub(ft, env, pre, d)) for ft in fts]
        return f"{vn}(" + ", ".join(args) + ")"

    def leaf(self, t, env, pre):
        k = t[0]
        vs = self.places(env, t)
        if vs and self.r.random() < 0.6:
            return self.r.choice(vs)
        if k in ("int", "bool", "char"):
            return self.lit(t)
        if k == "tup":
            return "(" + ", ".join(self.leafsub(x, env, pre) for x in t[1]) + ")"
        if k == "arr":
            if t[1][0] in ("int", "bool", "char") and self.r.random() < 0.5:
                return f"[{self.lit(t[1])}; {t[2]}]"
            return "[" + ", ".join(self.leafsub(t[1], env, pre) for _ in range(t[2])) + "]"
        if k == "st":
            return self.ctor_st(t, env, pre, 3)
        if k == "en":
            return self.ctor_en(t, env, pre, 3)
        raise ValueError(t)

    def leafsub(self, t, env, pre):
        e = self.leaf(t, env, pre)
        if t[0] in ("int", "bool", "char") or e.replace("_", "").replace(".", "").replace("*", "").isalnum():
            return e
        return self.hoist(pre, t, e)

    def int_expr(self, t, env, pre, d):
        b, s = t[1], t[2]
        r = self.r.random()
        a = lambda: self.expr(t, env, pre, d + 1)
        if r < 0.45:
            op = self.r.choice(["+%", "-%", "*%", "&", "|", "^", "+|", "-|", "+", "-"])
            return f"({a()} {op} {a()})"
        if r < 0.55:
            if s:
                return f"(-({a()}))" if self.r.random() < 0.3 else f"({a()} >> {self.r.randint(0, b - 1)})"
            return f"({a()} {self.r.choice(['/', '%'])} ({a()} | 1))"
        if r < 0.65:
            return f"({a()} {self.r.choice(['<<', '>>'])} {self.r.randint(0, b - 1)})"
        # conversions, through a typed local so the target type is fixed
        src = ("int",) + self.r.choice(INTS)
        e = self.hoist(pre, src, self.expr(src, env, pre, d + 1))
        sb, ss = src[1], src[2]
        if (ss == s and sb < b) or (not ss and s and sb < b):
            return self.hoist(pre, t, f"widen({e})")
        if r < 0.75 and src != t:
            o = self.hoist(pre, ("opt", t), f"narrow({e})") if False else None
            n = self.fresh("n")
            pre.append(f"{n}: {self.ts(t)} = match narrow({e}) {{ Some(q) -> q; None -> {self.lit(t)} }}")
            return n
        return self.hoist(pre, t, f"wrap({e})")

    def cond(self, env, pre, d):
        r = self.r.random()
        if d >= 3 or r < 0.2:
            vs = self.places(env, ("bool",))
            return self.r.choice(vs) if vs and r < 0.1 else self.r.choice(["true", "false"])
        if r < 0.7:
            t = ("int",) + self.r.choice(INTS) if r < 0.6 else self.r.choice([("char",), ("bool",)])
            ops = ["==", "!=", "<", "<=", ">", ">="] if t[0] == "int" else ["==", "!="]
            return f"({self.hoist(pre, t, self.expr(t, env, pre, d + 1))} {self.r.choice(ops)} {self.expr(t, env, pre, d + 1)})"
        if r < 0.8:
            return f"(not {self.cond(env, pre, d + 1)})"
        return f"({self.cond(env, pre, d + 1)} {self.r.choice(['and', 'or'])} {self.cond(env, pre, d + 1)})"

    def arm_body(self, t, env, d):
        body = self.expr(t, env, pre_local := [], d + 1)
        if not body.replace("_", "").replace(".", "").replace("*", "").isalnum():
            body = self.hoist(pre_local, t, body)  # arms/breaks do not get the expected type (checker gap)
        if pre_local:  # hoisted lets would escape the arm's binders: wrap in a block
            body = "{ " + "; ".join(pre_local) + "; " + body + " }"
        return body

    def loop_break(self, t, env, d):
        pl = []
        n = self.hoist(pl, t, self.expr(t, env, pl, d + 1))  # `break <literal>` is rejected (finding N5)
        return "; ".join(pl) + f"; break {n}"

    def match_expr(self, t, env, pre, d):
        r = self.r.random()
        if r < 0.25:  # integer / char literal patterns, guards
            st = ("int",) + self.r.choice(INTS) if r < 0.2 else ("char",)
            sv = self.hoist(pre, st, self.expr(st, env, pre, d + 1))
            arms = []
            seen = set()
            for _ in range(self.r.randint(1, 3)):
                ls = [l for l in (self.lit(st) for _ in range(self.r.randint(1, 2))) if not l.startswith("-") and l not in seen]
                ls = list(dict.fromkeys(ls))
                if not ls:  # negative literal patterns do not parse (finding N3); duplicates break codegen (N4)
                    continue
                seen.update(ls)
                pats = " | ".join(ls)
                g = f" if {self.cond(env, pre, d + 2)}" if self.r.random() < 0.3 else ""
                arms.append(f"{pats}{g} -> {self.arm_body(t, env, d)}")
            arms.append(f"_ -> {self.arm_body(t, env, d)}")
            return f"(match {sv} {{ " + "; ".join(arms) + " })"
        if r < 0.35:  # loop with break value
            k = self.fresh("k")
            pre.append(f"mut {k}: u32 = 0")
            lim = self.r.randint(0, 4)
            return f"(loop {{ {k} := {k} + 1; if {k} > {lim} {{ {self.loop_break(t, env, d)} }} }})"
        evs = [(n, vt) for n, vt in env if vt[0] == "en"]
        if not evs:
            return None
        n, et = self.r.choice(evs)
        arms = []
        vs = self.variants_of(et)
        guarded = False
        for vn, fts in vs:
            bs = [(self.fresh("b"), ft) for ft in fts]
            g = ""
            if self.r.random() < 0.2:
                g = f" if {self.cond(env + bs, [], 3)}"
                guarded = True
            arms.append(vn + (("(" + ", ".join(b for b, _ in bs) + ")") if bs else "") + g + " -> " + self.arm_body(t, env + bs, d))
        if guarded or self.r.random() < 0.2:
            arms.append(f"_ -> {self.arm_body(t, env, d)}")
        return f"(match {n} {{ " + "; ".join(arms) + " })"

    def call(self, t, env, pre, d):
        cs = [h for h in self.helpers if h[2] == t]
        if t[0] == "int" and t[1:] == (64, False) and self.r.random() < 0.3:
            # hash or trait/slice helpers
            vs = [(n, vt) for n, vt in env if vt[0] != "ref"]
            if vs:
                n, vt = self.r.choice(vs)
                if self.is_copy(vt) and self.r.random() < 0.5:
                    self.trait_inst(vt)
                    if self.mono:
                        return f"({self.h(vt)}(&{n}) *% 31 +% {self.h(vt)}(&{n}))" if self.r.random() < 0.5 else f"{self.h(vt)}(&{n})"
                    return f"hsum(&{n}, &{n})" if self.r.random() < 0.5 else f"{n}.hh()"
                return f"{self.h(vt)}(&{n})"
        if self.r.random() < 0.3:
            # generic getter on a generic struct
            gs = [(n, vt, f) for n, vt in env if vt[0] == "st" and vt[2] for f, ft in self.fields_of(vt) if ft == t]
            if gs:
                n, vt, f = self.r.choice(gs)
                td = self.sdef(vt[1])
                ft = dict(td[2])[f]
                if self.mono:
                    return f"{n}.{f}"
                g = f"get_{vt[1]}_{f}"
                if g not in self.getters:
                    self.getters[g] = f"fn {g}<t: Copy>(v: &{vt[1]}<t>) -> {self.ts(ft)} = v.{f}"
                return f"{g}(&{n})"
        if self.r.random() < 0.3 and self.is_copy(t):
            # generic library
            c = self.cond(env, pre, d + 1)
            a = self.hoist(pre, t, self.expr(t, env, pre, d + 1))
            b = self.hoist(pre, t, self.expr(t, env, pre, d + 1))
            self.used_lib.add("pick")
            if self.mono:
                pn = "pick_" + self.mangle(t)
                self.getters[pn] = f"fn {pn}(c: bool, a: {self.ts(t)}, b: {self.ts(t)}) -> {self.ts(t)} = if c {{ a }} else {{ b }}"
                return f"{pn}({c}, {a}, {b})"
            return f"pick({c}, {a}, {b})"
        if not cs:
            return None
        name, ps, _ = self.r.choice(cs)
        args = []
        for p in ps:
            if p[0] == "ref":
                vs = self.vars_of(env, p[1])
                if not vs:
                    return None
                args.append("&" + self.r.choice(vs))
            else:
                args.append(self.expr(p, env, pre, d + 1))
        return f"{name}(" + ", ".join(args) + ")"

    # ---------- closures, function values, dyn ----------
    def closure_body(self, t, env, d):
        """A closure body of type t over env, with its hoisted lets inside."""
        self.cl_depth += 1
        pl = []
        e = self.expr(t, env, pl, d + 1)
        self.cl_depth -= 1
        # Through a typed local: a closure's result type comes from its body, and a bare literal
        # would default to another integer type.
        r = self.hoist(pl, t, e)
        return "{ " + "; ".join(pl + [r]) + " }"

    def closure_expr(self, t, env, pre, d):
        """A value of Copy type t computed through a closure, a fn value or a dyn callable; every
        form is a block, so the closure and its borrows end with it."""
        T = self.ts(t)
        pt = self.scalar()
        PT = self.ts(pt)
        q = self.fresh("q")
        plain = [(n, vt) for n, vt in env if n.isidentifier()]
        copies = [(n, vt) for n, vt in plain if self.is_copy(vt)]
        arg = lambda: self.hoist(pre, pt, self.expr(pt, env, pre, d + 1))
        k = self.r.randrange(12)
        if k == 0:  # static call, captures by copy or by shared view
            c = self.fresh("c")
            body = self.closure_body(t, plain + [(q, pt)], d)
            return f"{{ {c} = ({q}: {PT}) -> {body}; (if {self.cond(env, pre, d + 1)} {{ {c}({arg()}) }} else {{ {c}({arg()}) }}) }}"
        if k == 1:  # move closure (copies only: a moved Box would be used again by main's hash)
            c = self.fresh("c")
            return f"{{ {c} = move ({q}: {PT}) -> {self.closure_body(t, copies + [(q, pt)], d)}; {c}({arg()}) }}"
        if k == 2:  # mutable capture
            acc, c = self.fresh("acc"), self.fresh("c")
            init = self.hoist(pre, t, self.expr(t, env, pre, d + 1))
            body = self.closure_body(t, plain + [(q, pt), (acc, t)], d)
            return f"{{ mut {acc}: {T} = {init}; mut {c} = ({q}: {PT}) -> {{ {acc} := {body} }}; {c}({arg()}); {c}({arg()}); {acc} }}"
        if k == 3:  # captureless closure as a fn pointer
            f = self.fresh("fp")
            return f"{{ {f}: fn ({PT} -> {T}) = ({q}: {PT}) -> {self.closure_body(t, [(q, pt)], d)}; {f}({arg()}) }}"
        if k == 4:  # a named function as a value
            cs = [h for h in self.helpers if h[2] == t and all(p[0] != "ref" for p in h[1]) and not (len(h[1]) == 1 and h[1][0][0] == "tup")]
            if cs:
                name, ps, _ = self.r.choice(cs)
                f = self.fresh("fv")
                sig = "()" if not ps else self.ts(ps[0]) if len(ps) == 1 else "(" + ", ".join(self.ts(x) for x in ps) + ")"
                args = ", ".join(self.hoist(pre, x, self.expr(x, env, pre, d + 1)) for x in ps)
                return f"{{ {f}: fn ({sig} -> {T}) = {name}; {f}({args}) }}"
            k = 5
        if k == 5:  # &dyn
            h, c = self.fresh("dyn_"), self.fresh("c")
            self.fns.append(f"fn {h}(f: &dyn ({PT} -> {T}), a: {PT}) -> {T} = f(a)")
            return f"{{ {c} = ({q}: {PT}) -> {self.closure_body(t, plain + [(q, pt)], d)}; {h}(&{c}, {arg()}) }}"
        if k == 6:  # &mut dyn
            h, acc, c = self.fresh("dynm_"), self.fresh("acc"), self.fresh("c")
            self.fns.append(f"fn {h}(f: &mut dyn (mut {PT} -> {T}), a: {PT}, b: {PT}) -> {T} {{ _ = f(a); f(b) }}")
            init = self.hoist(pre, t, self.expr(t, env, pre, d + 1))
            body = self.closure_body(t, plain + [(q, pt), (acc, t)], d)
            return f"{{ mut {acc}: {T} = {init}; mut {c} = ({q}: {PT}) -> {{ {acc} := {body}; {acc} }}; {h}(&mut {c}, {arg()}, {arg()}) }}"
        if k == 7:  # Box<dyn> that escapes
            h = self.fresh("dynb_")
            self.fns.append(f"fn {h}(f: Box<dyn (({PT} -> {T}) + Escape)>, a: {PT}) -> {T} = f(a)")
            return f"{h}(box(move ({q}: {PT}) -> {self.closure_body(t, copies + [(q, pt)], d)}), {arg()})"
        if k == 8:  # Box<dyn once> owning a Box
            h, bx = self.fresh("dyno_"), self.fresh("bx")
            self.fns.append(f"fn {h}(f: Box<dyn ((once () -> {T}) + Escape)>) -> {T} = f()")
            init = self.hoist(pre, t, self.expr(t, env, pre, d + 1))
            return f"{{ {bx}: Box<{T}> = box({init}); {h}(box(move () -> unbox({bx}))) }}"
        if k == 9:  # bounded type parameter
            h, c = self.fresh("gap_"), self.fresh("c")
            if self.r.random() < 0.5:
                self.fns.append(f"fn {h}<f: ({PT} -> {T})>(g: f, a: {PT}) -> {T} = g(a)")
                return f"{{ {c} = ({q}: {PT}) -> {self.closure_body(t, plain + [(q, pt)], d)}; {h}({c}, {arg()}) }}"
            self.fns.append(f"fn {h}<f: ({PT} -> {T})>(g: &f, a: {PT}) -> {T} = g(a)")
            return f"{{ {c} = ({q}: {PT}) -> {self.closure_body(t, plain + [(q, pt)], d)}; {h}(&{c}, {arg()}) }}"
        if k == 10:  # once through a bounded type parameter, owning a Box
            h, bx = self.fresh("gon_"), self.fresh("bx")
            self.fns.append(f"fn {h}<f: (once () -> {T})>(g: f) -> {T} = g()")
            init = self.hoist(pre, t, self.expr(t, env, pre, d + 1))
            return f"{{ {bx}: Box<{T}> = box({init}); {h}(() -> unbox({bx})) }}"
        # `become` through a fn pointer
        tr, lp, stepf = self.fresh("tr_"), self.fresh("lpv_"), self.fresh("st_")
        spre = []
        step = self.hoist(spre, t, self.expr(t, [("acc", t)], spre))
        self.fns.append(f"fn {stepf}(acc: {T}) -> {T} {{\n  " + ";\n  ".join(spre + [step]) + "\n}")
        self.fns.append(f"fn {tr}(f: fn ((u32, {T}) -> {T}), n: u32, acc: {T}) -> {T} {{ become f(n, acc) }}")
        self.fns.append(f"fn {lp}(n: u32, acc: {T}) -> {T} {{ if n == 0 {{ acc }} else {{ become {tr}({lp}, n - 1, {stepf}(acc)) }} }}")
        return f"{lp}({self.r.randint(0, 5)}, {self.hoist(pre, t, self.expr(t, env, pre, d + 1))})"

    # ---------- statements / functions ----------
    def block(self, env, ret, nstmts, is_main=False):
        lines = []
        env = list(env)
        muts = []
        for _ in range(nstmts):
            pre = []
            r = self.r.random()
            if r < 0.45 or not muts:
                t = self.ctype() if self.r.random() < 0.9 else self.boxy()
                n = self.fresh()
                e = self.expr(t, env, pre)
                ism = self.r.random() < 0.4
                lines += pre
                lines.append(f"{'mut ' if ism else ''}{n}: {self.ts(t)} = {e}")
                env.append((n, t))
                if ism:
                    muts.append((n, t))
            elif r < 0.75:
                n, t = self.r.choice(muts)
                tgts = self._wproj(n, t, 0)
                p, pt = self.r.choice(tgts)
                if pt[0] == "int" and self.r.random() < 0.2:
                    e = self.expr(pt, env, pre)
                    lines += pre
                    lines.append(f"{p} {self.r.choice(['+=', '-=', '*='])} {e}")
                else:
                    e = self.hoist(pre, pt, self.expr(pt, env, pre))
                    lines += pre
                    lines.append(f"{p} := {e}")
            elif r < 0.85:
                n, t = self.r.choice(muts)
                if self.is_copy(t) or t[0] == "st":
                    m = self.mut_helper(t)
                    lines.append(f"{m}(&mut {n})")
            elif r < 0.93:
                ats = [(n, vt) for n, vt in env if vt[0] == "arr" and self.is_copy(vt)]
                if ats:
                    n, at = self.r.choice(ats)
                    s = self.slice_helper(at[1])
                    v = self.fresh()
                    lines.append(f"{v}: u64 = {s}(&{n})")
                    env.append((v, ("int", 64, False)))
            elif not os.environ.get("GEN_NO_BECOME"):
                cts = [(n, vt) for n, vt in env if self.is_copy(vt)]
                if cts:
                    n, ct = self.r.choice(cts)
                    lp = self.loop_helper(ct)
                    v = self.fresh()
                    lines.append(f"{v}: {self.ts(ct)} = {lp}({self.r.randint(0, 5)}, {n})")
                    env.append((v, ct))
        if is_main:
            acc = "1"
            for n, t in env:
                if t[0] != "ref":
                    acc = f"({acc} *% 1000003 +% {self.h(t)}(&{n}))"
            lines.append(acc)
        else:
            pre = []
            e = self.hoist(pre, ret, self.expr(ret, env, pre))
            lines += pre
            lines.append(e)
        return lines

    def boxy(self):
        ncs = [s for s in self.structs if not s[3]]
        if ncs and self.r.random() < 0.6:
            return ("st", self.r.choice(ncs)[0], ())
        return ("box", self.ctype(1))

    def _wproj(self, p, t, d):
        res = [(p, t)] if self.is_copy(t) or d == 0 and t[0] != "st" else []
        if t[0] == "box":
            res = [(f"*{p}", t[1])]
            if t[1][0] == "st":
                res += [x for x in self._wproj(p, t[1], d + 1) if x[0] != p]
            return res
        if d > 2:
            return res
        if t[0] == "st":
            for f, ft in self.fields_of(t):
                if ft[0] == "box":
                    res.append((f"*{p}.{f}", ft[1]))
                else:
                    res += self._wproj(f"{p}.{f}", ft, d + 1)
        elif t[0] == "arr":
            i = self.r.randint(0, t[2] - 1)
            res += self._wproj(f"{p}[{i}]", t[1], d + 1)
        return res or [(p, t)]

    def mut_helper(self, t):
        name = self.fresh("m_")
        tg = self._wproj("p", t, 0)
        body = []
        env = [("p", ("ref", t))]
        rd = self._proj_reads(t)
        for _ in range(self.r.randint(1, 3)):
            pre = []
            q, qt = self.r.choice(tg)
            if q == "p":
                q = "*p"
            q = q if q.startswith("*") else q
            e = self.hoist(pre, qt, self.expr(qt, [(x, xt) for x, xt in rd], pre))
            body += pre + [f"{q} := {e}"]
        self.fns.append(f"fn {name}(p: &mut {self.ts(t)}) {{\n  " + ";\n  ".join(body) + "\n}")
        return name

    def _proj_reads(self, t):
        # names readable inside a helper taking `p: &T`: we expose `p.<field>` places via a pseudo-env
        return [("(*p)", t)]

    def trait_inst(self, t):
        key = self.ts(t)
        if key in self.insts:
            return
        self.insts[key] = f"instance Hh<{key}> {{ fn hh(x: &{key}) -> u64 = {self.h(t)}(x) }}"

    def slice_helper(self, et):
        name = self.fresh("sl_")
        self.fns.append(
            f"fn {name}(s: &[{self.ts(et)}]) -> u64 {{ mut i: usize = 0; mut acc: u64 = 5; while i < s.len() {{ acc := acc *% 31 +% {self.h(et)}(&s[i]); i := i + 1 }}; acc }}")
        return name

    def loop_helper(self, t):
        name = self.fresh("lp_")
        pre = []
        step = self.hoist(pre, t, self.expr(t, [("acc", t)], pre))
        stepf = self.fresh("st_")
        self.fns.append(f"fn {stepf}(acc: {self.ts(t)}) -> {self.ts(t)} {{\n  " + ";\n  ".join(pre + [step]) + "\n}")
        if self.diffsig and self.r.random() < 0.5:
            other = self.fresh("lq_")
            self.fns.append(f"fn {other}(n: u32, acc: {self.ts(t)}, extra: u64) -> {self.ts(t)} {{ become {name}(n, acc) }}")
            self.fns.append(
                f"fn {name}(n: u32, acc: {self.ts(t)}) -> {self.ts(t)} {{ if n == 0 {{ acc }} else {{ become {other}(n - 1, {stepf}(acc), 9) }} }}")
        elif os.environ.get("GEN_LOOP"):  # metamorphic twin: the same iteration as a while loop
            T = self.ts(t)
            self.fns.append(f"fn {name}(n: u32, acc: {T}) -> {T} {{ mut k: u32 = n; mut a: {T} = acc; while k > 0 {{ a := {stepf}(a); k := k - 1 }}; a }}")
        else:
            self.fns.append(f"fn {name}(n: u32, acc: {self.ts(t)}) -> {self.ts(t)} {{ if n == 0 {{ acc }} else {{ become {name}(n - 1, {stepf}(acc)) }} }}")
        return name

    def helper_fn(self):
        name = self.fresh("f_")
        ps = []
        for i in range(self.r.choice([0, 1, 2, 3, 3, 9, 12])):
            t = self.ctype()
            ps.append((f"a{i}", ("ref", t) if self.r.random() < 0.25 else t))
        ret = self.ctype()
        env = []
        for n, t in ps:
            env.append((n if t[0] != "ref" else f"(*{n})", t if t[0] != "ref" else t[1]))
        lines = self.block(env, ret, self.r.randint(0, 3))
        sig = ", ".join(f"{n}: {('&' + self.ts(t[1])) if t[0] == 'ref' else self.ts(t)}" for n, t in ps)
        self.fns.append(f"fn {name}({sig}) -> {self.ts(ret)} {{\n  " + ";\n  ".join(lines) + "\n}")
        self.helpers.append((name, [t for _, t in ps], ret))

    def program(self):
        self.gen_typedefs()
        for _ in range(self.r.randint(0, 4)):
            self.helper_fn()
        body = self.block([], None, self.r.randint(3, 10), is_main=True)
        lib = []
        if "pick" in self.used_lib:
            lib.append("fn pick<t: Copy>(c: bool, a: t, b: t) -> t = if c { a } else { b }")
        if self.insts:
            lib.append("trait Hh<t> { fn hh(x: &t) -> u64 }")
            lib.append("fn hsum<t: Hh>(a: &t, b: &t) -> u64 = a.hh() *% 31 +% b.hh()")
            lib += list(self.insts.values())
        lib += list(self.getters.values())
        if self.mono:
            gen_names = {s[0] for s in self.structs if s[1]} | {e[0] for e in self.enums if e[1]}
            kept = [l for l in self.out_types if l.split("type ")[1].split("<")[0].split("(")[0].split(" ")[0] not in gen_names]
            self.out_types = kept + [v for v in self.mono_defs.values() if v]
        return "\n".join(self.out_types + lib + self.fns + ["fn main() -> u64 {\n  " + ";\n  ".join(body) + "\n}"]) + "\n"


if __name__ == "__main__":
    print(G(int(sys.argv[1]), "--become-diffsig" in sys.argv).program(), end="")
