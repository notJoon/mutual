-- rejects borrow_conflict
type Header(title: u32, sub: u32)
type Body(n: u32)
type Document(header: Header, body: Body)
show(t: &u32) -> u32 { *t }
header(d: &Document) -> &Header { &d.header }
text(h: &Header) -> &u32 from h.title { &h.title }
clr(t: &mut u32) { *t := 0 }
example(d: &mut Document) -> u32 {
    t = text(header(&*d))
    clr(&mut d.header.title)
    show(t)
}
main() -> u32 {
    mut doc = Document(header: Header(title: 5, sub: 1), body: Body(n: 3))
    example(&mut doc)
}
