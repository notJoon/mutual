-- pair: EPB
-- expect: 42
type Op = Add(u32) | Stop
type M(op: Op, total: u32)
fn step(op: &mut Op, total: &mut u32) {
    match *op {
        Add(v) -> { *total := *total + v }
        Stop -> {}
    }
    *op := Stop
}
fn main() -> u32 {
    mut b = box(M(op: Add(40), total: 2))
    op = &mut b.op
    total = &mut b.total
    step(&mut *op, &mut *total)
    step(&mut *op, &mut *total)
    *total
}
