-- rejects use_of_moved_value
type T(n: u32)
type P(a: T, b: T)
fn take(x: T) {}
fn drain(x: T) { take(x) }
fn read(p: &P) -> u32 { p.b.n }
fn main() -> u32 {
    mut p = P(a: T(n: 1), b: T(n: 5))
    drain(p.a)
    read(&p)
}
