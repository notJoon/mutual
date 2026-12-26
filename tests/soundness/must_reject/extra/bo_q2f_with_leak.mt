fn with<f: ?Escape + (once &mut u32 -> ())>(cell: &mut u32, k: f) { k(&mut *cell) }
fn main() -> u32 {
    mut a: u32 = 1
    mut b: u32 = 2
    mut saved = &mut b
    with(&mut a, t -> { saved := t })
    a := 5
    *saved
}
