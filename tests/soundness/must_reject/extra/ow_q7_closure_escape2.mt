fn call<f: ?Escape>(k: f) where f: once &mut u64 -> () {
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
