fn main() -> u32 {
    a: [u32; 2] = [1, 2]
    for &mut x in &a {
        _ = x
    }
    0
}
