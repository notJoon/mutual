-- pair: BW
-- expect: 42
fn main() -> u32 {
    mut b = box(0)
    mut i: u32 = 0
    while i < 7 {
        b := box(*b + 6)
        i := i + 1
    }
    *b
}
