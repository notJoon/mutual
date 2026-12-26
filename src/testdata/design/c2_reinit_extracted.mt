-- returns 5
type T(n: u32)
type P(a: T, b: T)
take(x: T) {}
drain(x: T) { take(x) }
fresh() -> T { T(n: 2) }
read(p: &P) -> u32 { p.b.n }
main() -> u32 {
    mut p = P(a: T(n: 1), b: T(n: 5))
    drain(p.a)
    p.a := fresh()
    read(&p)
}
