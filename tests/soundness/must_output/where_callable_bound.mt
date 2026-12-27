fn call<f: ?Escape>(k: f, x: u32) -> u32 where f: u32 -> u32 { k(x) }
fn main() -> u32 {
    y: u32 = 10
    call(n -> n + y, 32)
}
