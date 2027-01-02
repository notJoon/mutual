// An exclusive argument passed to a shared parameter borrows only what the callee reads.
struct L { buf: [u8; 2], pos: u8 }

fn pos_of(l: &L) -> u8 { l.pos }

fn main() {
  mut lx = L { buf: [4, 5], pos: 1 }
  w = &mut lx.buf[0]
  print(pos_of(&mut lx))
  *w := 9
  print(lx.buf[0])
}
