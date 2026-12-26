-- rejects use_of_moved_value
type T(n: u32)
type P(a: T, b: T)
take(x: T) {}
read(p: &P) -> u32 { p.b.n }
main() -> u32 {
    mut p = P(a: T(n: 1), b: T(n: 5))
    take(p.a)
    read(&p)
}
