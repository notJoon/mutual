fn main() -> u64 {
  a: [u64; 2] = [5, 6]
  b: Box<[u64; 2]> = box(a)
  b[1]
}
