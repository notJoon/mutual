fn is_small(x: i8) -> bool = 0 > x and x / 2 == -3

fn sum(a: u32, b: u32) -> u32 = a + b

fn ordered() -> bool {
    mut x: u32 = 10
    sum(x, { x := 3; x }) == 13
}

fn main() -> u64 {
    mut n: u8 = 250
    n := n +% 10
    if ordered() and is_small(-6) and n == 4 and (n -| 9) == 0 {
        4294967338
    } else {
        0
    }
}
