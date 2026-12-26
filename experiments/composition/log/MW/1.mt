-- pair: MW
-- expect: 42
fn step(x: &mut u32, i: &mut u32) {
    *i := *i + 1
    *x := *x + *i
}
fn main() -> u32 {
    mut x: u32 = 14
    mut i: u32 = 0
    while i < 100 {
        step(&mut x, &mut i)
        if i < 7 {
            continue
        }
        break
    }
    x
}
