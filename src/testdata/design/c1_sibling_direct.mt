-- returns 5
type T(n: u32)
type P(a: T, b: T)
take(x: T) {}
read(t: &T) -> u32 { t.n }
main() -> u32 {
    mut p = P(a: T(n: 1), b: T(n: 5))
    take(p.a)
    read(&p.b)
}
