// The callee reads the element held by a live exclusive view.
struct L { buf: [u8; 2], pos: u8 }

fn pos_of(l: &L) -> u8 { l.buf[1] }

fn main() {
  mut lx = L { buf: [4, 5], pos: 1 }
  w = &mut lx.buf[0]
  print(pos_of(&mut lx))
  *w := 9
  print(lx.buf[0])
}
