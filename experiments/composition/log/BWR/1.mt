-- pair: BWR
-- expect: 42
fn go(n: u32, acc: Box<u32>) -> u32 {
    mut i: u32 = 0
    mut cell = acc
    while i < 3 {
        *cell := *cell + 1
        i := i + 1
    }
    if n == 0 {
        *cell
    } else {
        become go(n - 1, cell)
    }
}
fn main() -> u32 = go(13, box(0))
