struct T { n: u32 }
struct S { b: Box<T> }
fn take(t: T) -> u32 = t.n
fn main() -> u32 {
    s = S(b: box(T(n: 3)))
    take(*s.b)
}
