-- pair: TV
-- expect: 42
struct P { x: u32, y: u32 }
trait Head { fn head(&self) -> &u32 from self }
instance Head for P { fn head(&self) -> &u32 from self { &self.x } }
fn main() -> u32 {
    mut p = P(x: 21, y: 0)
    r = p.head()
    p.y := 0
    *r + *r + p.y
}
