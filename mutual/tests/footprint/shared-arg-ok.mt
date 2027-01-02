// A shared argument borrows only its footprint, so a later argument may write elsewhere.
struct L { buf: [u8; 2], pos: u8 }

fn first(l: &L, n: u8) -> u8 { l.buf[0] + n }

fn main() {
  mut lx = L { buf: [4, 5], pos: 0 }
  print(first(&lx, {
    lx.pos := 1
    lx.pos
  }))
}
