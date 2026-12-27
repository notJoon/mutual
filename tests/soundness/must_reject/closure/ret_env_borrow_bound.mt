fn call<f: ?Escape + (() -> &u32)>(k: f) -> &u32 = k()
fn main() -> u32 {
    v: u32 = 5
    r = call(move () -> &v)
    *r
}
