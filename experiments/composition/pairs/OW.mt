-- pair: OW
-- expect: 42
fn init(dst: &out u32, i: u32) {
    *dst := i * 2
}
fn main() -> u32 {
    mut i: u32 = 0
    mut s: u32 = 0
    while i < 7 {
        mut x: u32 = 0
        init(&out x, i)
        s := s + x
        i := i + 1
    }
    s
}
