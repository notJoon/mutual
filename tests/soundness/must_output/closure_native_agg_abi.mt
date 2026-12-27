-- expect: 1305 (q = (11, 27, 78); r = (112, 54, 81); s = (1113, 108, 84))
-- aggregates through a fn pointer with eight arguments, a `&dyn` and a static closure call, at -O0 too
copy struct P { a: u64, b: u64, c: u64 }
fn shift(p: P, x1: u64, x2: u64, x3: u64, x4: u64, x5: u64, x6: u64, x7: u64) -> P = P(a: p.a + x1, b: p.b + x7, c: p.c * x2 + x3 + x4 + x5 + x6)
fn apply(f: fn ((P, u64, u64, u64, u64, u64, u64, u64) -> P), p: P) -> P = f(p, 1, 2, 3, 4, 5, 6, 7)
fn viad(f: &dyn ((P, u64) -> P), p: P) -> P = f(p, 100)
fn main() -> u64 {
    q = apply(shift, P(a: 10, b: 20, c: 30))
    k = P(a: 1, b: 2, c: 3)
    c = (p: P, n: u64) -> P(a: p.a + k.a + n, b: p.b * k.b, c: p.c + k.c)
    r = viad(&c, q)
    s = c(r, 1000)
    s.a + s.b + s.c
}
