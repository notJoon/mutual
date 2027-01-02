// A write through a reborrow inside the callee is recorded at the place it reaches.
struct L { buf: [u8; 2], pos: u8 }

impl L {
  fn bump(&mut self) {
    r = &mut self.pos
    *r := *r + 1
  }
}

fn main() {
  mut lx = L { buf: [4, 5], pos: 0 }
  w = &lx.buf[0]
  lx.bump()
  print(*w)
}
