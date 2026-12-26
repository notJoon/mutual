-- pair: BWU_bad
-- expect: reject
-- why: The box is moved on the loop exit path and then dereferenced for the tuple destructure.
fn step(t: (u32, u32)) -> (u32, u32) {
    (i, s) = t
    (i + 1, s + i)
}
fn main() -> u32 {
    mut b = box((1, 0))
    loop {
        (i, s) = *b
        if i > 10 {
            last = b
            break
        }
        *b := step((i, s))
    }
    (_, total) = *b
    total
}
