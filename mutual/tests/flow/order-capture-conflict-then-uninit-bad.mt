// Closure captures are checked in order: the borrowed `x` is reported before the unassigned `n`.
fn main() {
  mut x = 1u8
  r = &mut x
  mut n: u8
  f = () -> x + n
  *r := 2
  print(f())
}
