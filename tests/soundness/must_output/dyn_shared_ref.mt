-- expect: 42 (37 + 5)
fn call_it(f: &dyn (u32 -> u32), x: u32) -> u32 = f(x)
fn main() -> u32 {
    k: u32 = 5
    c = (x: u32) -> x + k
    call_it(&c, 37)
}
