struct A { x: u32 }
struct B { x: u32 }
trait G { fn get(&self, o: &u32) -> &u32 }
instance G for A { fn get(&self, o: &u32) -> &u32 = &self.x }
instance G for B { fn get(&self, o: &u32) -> &u32 = o }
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
