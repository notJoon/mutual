// A buffer view permits a direct position update.
struct Lexer { buf: [u8; 4], pos: u32 }

fn main() {
    mut lx = Lexer { buf: [1, 7, 3, 4], pos: 1 }
    w = &lx.buf[lx.pos]
    lx.pos := lx.pos + 1
    print(*w)
}
