struct A { x: u32 }
struct B { x: u32 }
trait G<t> { fn get(obj: &t, o: &u32) -> &u32 }
instance G<A> { fn get(obj: &A, o: &u32) -> &u32 = &obj.x }
instance G<B> { fn get(obj: &B, o: &u32) -> &u32 = o }
fn pick<t: G>(s: &t, o: &u32) -> &u32 {
    r: &u32 = s.get(o)
    r
}
fn main() -> u32 {
    b = B(x: 1)
    mut y: u32 = 2
    r = pick(&b, &y)
    *r
}
