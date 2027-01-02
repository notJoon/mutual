// A method that reads the moved value cannot be called.
struct L { buf: [u8; 2], pos: u8 }

impl L {
  fn noop(&mut self) { print(self.pos) }
}

fn main() {
  mut lx = L { buf: [4, 5], pos: 7 }
  t = lx
  lx.noop()
  print(t.pos)
}
