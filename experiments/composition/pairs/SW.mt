-- pair: SW
-- expect: 42
struct C { i: u32, sum: u32 }
fn main() -> u32 {
    mut c = C(i: 0, sum: 0)
    loop {
        if c.i == 7 {
            break
        }
        c.sum := c.sum + 6
        c.i := c.i + 1
    }
    c.sum
}
