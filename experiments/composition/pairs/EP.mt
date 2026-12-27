-- pair: EP
-- expect: 42
enum Op { Add(u32), Double }
struct M { acc: u32, op: Op }
fn apply(dst: &mut u32, op: &Op) {
    match *op {
        Add(n) -> { *dst := *dst + n }
        Double -> { *dst := *dst * 2 }
    }
}
fn main() -> u32 {
    mut m = M(acc: 1, op: Add(20))
    acc = &mut m.acc
    apply(&mut *acc, &m.op)
    m.op := Double
    apply(&mut m.acc, &m.op)
    m.acc
}
