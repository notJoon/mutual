// The same expression split into temporaries reports the same first diagnostic.
fn main() {
  mut x = 1u8
  r = &mut x
  n = box(2u8)
  m = n
  t1 = x
  t2 = n
  t = (t1, t2)
  *r := 2
  print(unbox(m))
}
