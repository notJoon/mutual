-- pair: SMO
-- expect: 42
struct P { x: u32, y: u32 }
fn make(p: &out P, x: u32) {
    *p := P(x: x, y: 0)
}
fn fill_y(p: &mut P) {
    p.y := p.x + 2
}
fn main() -> u32 {
    mut p = P(x: 0, y: 0)
    make(&out p, 20)
    fill_y(&mut p)
    p.x + p.y
}
