struct S { k: u64, b: Box<[u64; 2]> }
fn main() -> u64 {
  a: [u64; 2] = [5, 6]
  s: S = S(k: 1, b: box(a))
  s.b[1]
}
