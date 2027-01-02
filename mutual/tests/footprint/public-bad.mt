// A public method is judged by its signature and borrows the whole receiver.
struct L { buf: [u8; 2], pos: u8 }

impl L {
  pub fn bump(&mut self) { self.pos := self.pos + 1 }
}

fn main() {
  mut lx = L { buf: [4, 5], pos: 0 }
  w = &lx.buf[0]
  lx.bump()
  print(*w)
}
