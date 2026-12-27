-- returns 5
struct T { n: u32 }
struct P { a: T, b: T }
fn take(x: T) {}
fn fresh() -> T { T(n: 2) }
fn read(p: &P) -> u32 { p.b.n }
fn main() -> u32 {
    mut p = P(a: T(n: 1), b: T(n: 5))
    take(p.a)
    p.a := fresh()
    read(&p)
}
