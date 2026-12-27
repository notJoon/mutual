-- accepts
struct Header { title: u32, sub: u32 }
extern fn text(h: &Header) -> &u32 from h.title
fn example(h: &mut Header) -> u32 {
    t = unsafe { text(&*h) }
    h.sub := 0
    *t
}
