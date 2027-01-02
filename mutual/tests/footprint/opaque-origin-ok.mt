// An argument reached through a known origin borrows only the footprint path, so a later
// argument may write a sibling field.
struct H { pad: u32, title: u32 }
struct D { header: H, other: u32 }

fn get_h(d: &D) -> &H { &d.header }

fn read_title(h: &H, n: u32) { print(h.title + n) }

fn main() {
  mut d = D { header: H { pad: 0, title: 1 }, other: 2 }
  h = get_h(&d)
  read_title(h, {
    d.header.pad := 9
    d.header.pad
  })
  print(d)
}
