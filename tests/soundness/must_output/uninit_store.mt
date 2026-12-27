struct B { v: Box<u32> }
linear struct T { n: u32 }
fn take(t: T) -> u32 { T(n: n) = t; n }
fn main() -> u32 {
    mut b: B
    b := B(v: box(4))
    b := B(v: box(5))
    mut t: T
    t := T(n: 2)
    *b.v + take(t)
}
