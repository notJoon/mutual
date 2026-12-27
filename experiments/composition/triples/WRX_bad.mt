-- pair: WRX_bad
-- expect: reject
-- why: A view of c.total is held while the loop writes c.total and is read afterwards.
pub struct Q { pub n: u32, pub total: u32 }
pub fn total_of(q: &Q) -> &u32 from q.total = &q.total
fn go(q: Q) -> u32 {
    mut c = q
    r = total_of(&c)
    while c.n > 0 {
        c.total := c.total + 2
        c.n := c.n - 1
        if c.n % 4 == 0 {
            break
        }
    }
    if c.n == 0 {
        *r
    } else {
        become go(c)
    }
}
fn main() -> u32 = go(Q(n: 21, total: 0))
