-- expect: 17235 (16128 + 1107)
-- `become` with ten arguments: more than a `tailcc` call passes in registers (garbage at -O0 before the spill buffer)
fn f(n: u64, a: u64, b: u64, c: u64, d: u64, e: u64, g: u64, h: u64, i: u64, j: u64) -> u64 =
    if n == 0 { a + b + c + d + e + g + h + i * 100 + j * 1000 } else { become f(n - 1, a, b, c, d, e, g, h, i + 1, j + 2) }
fn main() -> u64 {
    x = f(3, 1, 2, 3, 4, 5, 6, 7, 8, 9)
    y = f(0, 1, 1, 1, 1, 1, 1, 1, 1, 1)
    x + y
}
