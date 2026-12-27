enum E { Empty, K(x: u32, y: u32) }
fn main() -> u32 {
    e = K(y: 4, x: 2)
    match e {
        K(y: 2, ..) -> 0
        K(y: 4, x: n) -> 40 + n
        K(x: n, ..) -> n
        Empty -> 0
    }
}
