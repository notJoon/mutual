// An exclusive result renewed in a loop conflicts with the previous one while it is live.
struct H { title: u32, sub: u32 }
struct B { n: u32 }
struct D { header: H, body: B }
fn title_mut(d: &mut D) -> &mut u32 { &mut d.header.title }
fn main() {
    mut d = D { header: H { title: 3, sub: 4 }, body: B { n: 0 } }
    mut r = title_mut(&mut d)
    mut i = 0u32
    while i < 3 {
        s = title_mut(&mut d)
        *r := i
        r := s
        i := i + 1
    }
    print(d.header.title)
}
