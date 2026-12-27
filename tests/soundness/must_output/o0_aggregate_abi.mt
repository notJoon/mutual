fn id(x: (u32, u32, u32, u32, u32)) -> (u32, u32, u32, u32, u32) = x
fn main() -> u64 {
  t: (u32, u32, u32, u32, u32) = id((1, 2, 3, 4, 5))
  k: i64 = 2
  v: i64 = 1 +| k
  (a, b, c, d, e) = t
  widen(a) +% widen(b) +% widen(c) +% widen(d) +% widen(e) +% wrap(v)
}
