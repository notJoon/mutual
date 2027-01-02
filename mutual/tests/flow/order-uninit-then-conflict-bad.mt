// An unassigned first operand is reported before the conflicting second operand.
fn add(a: u8, b: u8) -> u8 { a + b }

fn main() {
  mut x = 1u8
  r = &mut x
  mut n: u8
  print(add(n, x))
  *r := 2
}
