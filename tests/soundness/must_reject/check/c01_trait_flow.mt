struct A { x: u32 }
struct B { x: u32 }
trait G<t> { fn store(obj: &t, dst: &mut &u32, o: &u32) }
instance G<A> { fn store(obj: &A, dst: &mut &u32, o: &u32) {} }
instance G<B> { fn store(obj: &B, dst: &mut &u32, o: &u32) { *dst := o } }
fn g<t: G>(s: &t, dst: &mut &u32, o: &u32) { s.store(&mut dst, o) }
fn main() -> u32 {
    b = B(x: 1)
    a: u32 = 1
    mut r: &u32 = &a
    mut y: u32 = 2
    g(&b, &mut r, &y)
    y := 9
    *r
}
