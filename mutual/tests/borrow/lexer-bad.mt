// A direct write to the buffer conflicts with a live buffer view.
struct Lexer { buf: [u8; 4], pos: u32 }

fn main() {
  mut lx = Lexer { buf: [1, 7, 3, 4], pos: 1 }
  w = &lx.buf[lx.pos]
  lx.buf[1] := 0
  print(*w)
}
