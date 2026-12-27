fn main() -> u32 {
  d: u32 = 0
  y: u32 = 1
  mut r: &u32 = &y
  mut z: u32 = 2
  p: &mut &u32 = &mut r
  *p := &z
  q: &u32 = &*r
  v = *q
  z := 9
  v
}
