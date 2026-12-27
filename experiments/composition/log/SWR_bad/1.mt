-- pair: SWR_bad
-- expect: reject
-- why: become passes the struct s that was already moved into cur before the loop.
struct St { n: u32, acc: u32 }
fn go(s: St) -> u32 {
    mut cur = s
    mut i: u32 = 0
    while i < 2 {
        if cur.n == 0 {
            break
        }
        cur := St(n: cur.n - 1, acc: cur.acc + cur.n)
        i := i + 1
    }
    if cur.n == 0 {
        cur.acc
    } else {
        become go(s)
    }
}
fn main() -> u32 = go(St(n: 8, acc: 0))
