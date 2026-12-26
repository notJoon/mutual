-- pair: BWU
-- expect: 55
fn step(t: (u32, u32)) -> (u32, u32) {
    (i, s) = t
    (i + 1, s + i)
}
fn main() -> u32 {
    mut b = box((1, 0))
    loop {
        (i, s) = *b
        if i > 10 {
            break
        }
        *b := step((i, s))
    }
    (_, total) = *b
    total
}
