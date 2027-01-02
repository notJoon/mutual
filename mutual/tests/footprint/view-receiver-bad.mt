// Through a view receiver, a method writing the viewed field still conflicts.
struct L { buf: [u8; 2], pos: u8 }

impl L {
  fn bump(&mut self) { self.buf[0] := 1 }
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
