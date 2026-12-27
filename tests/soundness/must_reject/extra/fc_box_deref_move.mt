-- Rule 29: `*b` allows only Copy reads, writes and borrows; moving the contents needs `unbox`.
struct P { a: u32 }
fn g(p: P) -> u32 { p.a }
fn main() -> u32 {
    k = box(P(a: 1))
    g(*k)
}
