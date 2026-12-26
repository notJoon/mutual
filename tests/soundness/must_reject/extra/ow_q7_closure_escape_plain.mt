fn call<f: (once &mut u64 -> ()) + ?Escape>(k: f) {
    mut local: u64 = 1
    k(&mut local)
}
fn main() -> u64 {
    mut y: u64 = 0
    mut r = &mut y
    call(t -> { r := t })
    *r := 9
    *r
}
