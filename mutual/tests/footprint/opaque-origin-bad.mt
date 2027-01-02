// An argument reached through an opaque origin (a public callee's result) borrows the whole
// owner the view may point into, so a later argument cannot write the field the callee reads.
struct H { pad: u32, title: u32 }
struct D { header: H, other: u32 }

pub fn get_h(d: &D) -> &H { &d.header }

fn read_title(h: &H, n: u32) { print(h.title + n) }

fn main() {
  mut d = D { header: H { pad: 0, title: 1 }, other: 2 }
  h = get_h(&d)
  read_title(h, {
    d.header.title := 9
    0
  })
}
