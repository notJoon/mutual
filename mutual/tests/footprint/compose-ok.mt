// A private wrapper inherits its callee's footprint.
struct L { buf: [u8; 2], pos: u8 }

fn inner(l: &mut L) { l.pos := l.pos + 1 }

fn outer(l: &mut L) { inner(l) }

fn main() {
  mut lx = L { buf: [4, 5], pos: 0 }
  w = &lx.buf[0]
  outer(&mut lx)
  print(*w)
}
