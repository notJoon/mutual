-- pair: WRX
-- expect: 42
pub struct Q { pub n: u32, pub total: u32 }
pub fn total_of(q: &Q) -> &u32 from q.total = &q.total
fn go(q: Q) -> u32 {
    mut c = q
    while c.n > 0 {
        c.total := c.total + 2
        c.n := c.n - 1
        if c.n % 4 == 0 {
            break
        }
    }
    if c.n == 0 {
        *total_of(&c)
    } else {
        become go(c)
    }
}
fn main() -> u32 = go(Q(n: 21, total: 0))
