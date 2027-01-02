// A method that touches nothing can be called on a value that was moved out entirely.
struct L { buf: [u8; 2], pos: u8 }

impl L {
  fn noop(&mut self) {}
}

fn main() {
  mut lx = L { buf: [4, 5], pos: 7 }
  t = lx
  lx.noop()
  print(t.pos)
}
