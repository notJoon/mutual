fn same<t: Eq>(a: t, b: t) -> bool = a == b
fn count<t: Ord>(a: t, b: t) -> u32 = if same(a, b) { 1 } else { 0 }
fn main() -> u32 {
    x: i8 = -1
    y: i8 = -1
    r: u32 = if same(x, y) { 10 } else { 0 }
    r + (if same(true, false) { 100 } else { 0 }) + count('a', 'a')
}
