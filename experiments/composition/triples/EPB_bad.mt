-- pair: EPB_bad
-- expect: reject
-- why: Reassigning the Box frees the allocation while the two disjoint field borrows are still used.
enum Op { Add(u32), Stop }
struct M { op: Op, total: u32 }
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
    b := box(M(op: Stop, total: 0))
    step(&mut *op, &mut *total)
    *total
}
