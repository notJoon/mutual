// Within one step the operands are checked in order: the moved `n` comes before the conflict on `x`.
fn add(a: Box<u8>, b: u8) -> u8 { unbox(a) + b }

fn main() {
  mut x = 1u8
  r = &mut x
  n = box(2u8)
  m = n
  print(add(n, x))
  *r := 2
  print(unbox(m))
}
