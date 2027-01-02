// The wrapped callee writes the buffer.
struct L { buf: [u8; 2], pos: u8 }

fn inner(l: &mut L) { l.buf[1] := 0 }

fn outer(l: &mut L) { inner(l) }

fn main() {
  mut lx = L { buf: [4, 5], pos: 0 }
  w = &lx.buf[0]
  outer(&mut lx)
  print(*w)
}
