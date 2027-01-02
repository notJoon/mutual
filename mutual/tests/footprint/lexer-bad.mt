// A method that also writes the buffer conflicts with the live buffer view.
struct Lexer { buf: [u8; 4], pos: usize }

impl Lexer {
  fn peek(&self) -> &u8 { &self.buf[self.pos] }

  fn bump(&mut self) {
    self.pos := self.pos + 1
    self.buf[0] := 0
  }
}

fn main() {
  mut lx = Lexer { buf: [1, 7, 3, 4], pos: 1 }
  w = lx.peek()
  lx.bump()
  print(*w)
  print(lx.pos)
}
