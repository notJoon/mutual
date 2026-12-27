-- expect: 10
fn even(n: u32) -> bool = if n == 0 { true } else { odd(n - 1) }
fn odd(n: u32) -> bool = if n == 0 { false } else { even(n - 1) }
fn pick(b: bool) -> fn (u32 -> bool) = if b { even } else { odd }
fn main() -> u32 {
    e = pick(true)
    o = pick(false)
    a: u32 = if e(10) { 1 } else { 0 }
    b: u32 = if o(7) { 9 } else { 0 }
    a + b
}
