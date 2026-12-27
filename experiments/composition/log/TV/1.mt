-- pair: TV
-- expect: 42
struct P { x: u32, y: u32 }
trait Head { fn head(&self) -> &u32 from self }
instance Head for P { fn head(&self) -> &u32 from self { &self.x } }
fn twice<a: Head>(v: &a) -> u32 {
    r = v.head()
    *r + *r
}
fn main() -> u32 {
    p = P(x: 21, y: 0)
    twice(&p)
}
