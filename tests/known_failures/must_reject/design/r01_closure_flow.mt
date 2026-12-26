fn apply<f: ?Escape + (mut &u32 -> ())>(x: &u32, mut k: f) { k(x) }
fn main() -> u32 {
    y: u32 = 5
    mut slot = &y
    mut z: u32 = 7
    apply(&z, x -> { slot := x })
    z := 9
    *slot
}
