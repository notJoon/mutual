// A closure captures `x` while it is borrowed; the capture conflict is reported before the move error inside the body.
fn main() {
  mut x = 1u8
  r = &mut x
  f = () -> { b = box(1u8); c = b; unbox(b) + x }
  *r := 2
  print(f())
}
