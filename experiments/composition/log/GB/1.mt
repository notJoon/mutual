-- pair: GB
-- expect: 42
fn set<t: Copy>(b: &mut Box<t>, v: t) {
    **b := v
}
fn take<t>(b: Box<t>) -> t = unbox(b)
fn main() -> u32 {
    mut b = box(1)
    set(&mut b, 40)
    c = box(2)
    take(b) + take(c)
}
