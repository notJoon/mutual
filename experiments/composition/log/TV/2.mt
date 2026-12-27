-- pair: TV
-- expect: 42
struct P { x: u32, y: u32 }
trait Head<t> { fn head(v: &t) -> &u32 from v }
instance Head<P> { fn head(v: &P) -> &u32 from v { &v.x } }
fn main() -> u32 {
    mut p = P(x: 21, y: 0)
    r = p.head()
    p.y := 0
    *r + *r + p.y
}
