fn apply<f: ?Escape + (mut &u32 -> ())>(x: &u32, mut cb: f) { cb(x) }
fn bad() -> u32 {
    y: u32 = 2
    mut v: &u32 = &y
    mut x: u32 = 1
    apply(&x, p -> { v := p })
    x := 9
    *v
}
fn main() -> u32 { 0 }
