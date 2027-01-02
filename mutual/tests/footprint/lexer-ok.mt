// A method that writes only the position leaves a live buffer view valid.
struct Lexer { buf: [u8; 4], pos: usize }

impl Lexer {
  fn peek(&self) -> &u8 { &self.buf[self.pos] }

  fn bump(&mut self) { self.pos := self.pos + 1 }
}

fn main() {
  mut lx = Lexer { buf: [1, 7, 3, 4], pos: 1 }
  w = lx.peek()
  lx.bump()
  print(*w)
  print(lx.pos)
}
