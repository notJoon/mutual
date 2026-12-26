fn with_tmp<f: ?Escape + (mut &u32 -> ())>(mut k: f) { y: u32 = 1; k(&y) }
fn main() -> u32 {
    z: u32 = 0
    mut v: &u32 = &z
    with_tmp(p -> { v := p })
    *v
}
