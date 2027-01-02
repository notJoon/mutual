// Writing the buffer in the method needs it exclusively while the view is live.
struct Lexer { buf: [u8; 4], pos: usize }

impl Lexer {
  fn peek(&self) -> &u8 { &self.buf[self.pos] }

  fn advance(&mut self) -> u8 {
    c = self.buf[self.pos]
    self.buf[0] := c
    self.pos := self.pos + 1
    c
  }
}

fn main() {
  mut lx = Lexer { buf: [1, 7, 3, 4], pos: 1 }
  w = lx.peek()
  print(lx.advance())
  print(*w)
}
