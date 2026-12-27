fn fill(dst: &out u32, v: u32) { *dst := v }

fn main() -> u32 {
    f: fn ((&out u32, u32) -> ()) = fill
    mut x: u32
    f(&out x, 42)
    x
}
