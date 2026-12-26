fn call<f: ?Escape + (() -> &u32)>(k: f) -> &u32 = k()
fn bad() -> &u32 {
    x: u32 = 5
    p = &x
    call(() -> p)
}
fn main() -> u32 { 0 }
