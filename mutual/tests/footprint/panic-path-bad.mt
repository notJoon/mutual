// A write that happens only on a path ending in panic still conflicts.
struct L { buf: [u8; 2], pos: u8 }

impl L {
  fn fail(&mut self, stop: bool) {
    self.pos := 1
    if stop {
      self.buf[0] := 0
      panic()
    }
  }
}

fn main() {
  mut lx = L { buf: [4, 5], pos: 0 }
  w = &lx.buf[0]
  lx.fail(false)
  print(*w)
}
