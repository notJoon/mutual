// A receiver that is already a view checks the footprint against the view's origin.
struct L { buf: [u8; 2], pos: u8 }

impl L {
  fn bump(&mut self) { self.pos := self.pos + 1 }
}

fn drive(lx: &mut L) {
  w = &lx.buf[0]
  lx.bump()
  print(*w)
}

fn main() {
  mut lx = L { buf: [4, 5], pos: 0 }
  drive(&mut lx)
  print(lx.pos)
}
