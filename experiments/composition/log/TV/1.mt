-- pair: TV
-- expect: 42
struct P { x: u32, y: u32 }
trait Head<t> { fn head(v: &t) -> &u32 from v }
instance Head<P> { fn head(v: &P) -> &u32 from v { &v.x } }
fn twice<a: Head>(v: &a) -> u32 {
    r = v.head()
    *r + *r
}
fn main() -> u32 {
    p = P(x: 21, y: 0)
    twice(&p)
}
