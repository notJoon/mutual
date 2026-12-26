-- accepts
type Header(title: u32, sub: u32)
extern text(h: &Header) -> &u32 from h.title
example(h: &mut Header) -> u32 {
    t = unsafe { text(&*h) }
    h.sub := 0
    *t
}
