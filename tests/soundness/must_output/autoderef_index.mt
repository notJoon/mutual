-- expect: 6
fn main() -> u32 {
  a = box([5, 6])
  r = &a
  r[1]
}
