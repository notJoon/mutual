// A write before a panic still counts, but a write to another field does not conflict.
struct L { buf: [u8; 2], pos: u8 }

impl L {
  fn fail(&mut self, stop: bool) {
    self.pos := 1
    if stop { panic() }
  }
}

fn main() {
  mut lx = L { buf: [4, 5], pos: 0 }
  w = &lx.buf[0]
  lx.fail(false)
  print(*w)
}
