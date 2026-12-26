-- rejects borrow_conflict
type Header(title: u32, sub: u32)
type Body(n: u32)
type Document(header: Header, body: Body)
show(t: &u32) -> u32 { *t }
title(d: &Document) -> &u32 { &d.header.title }
normalize(b: &mut Body) { b.n := 0 }
example(d: &mut Document) -> u32 {
    body = &mut d.body
    t = title(&*d)
    normalize(body)
    show(t)
}
main() -> u32 {
    mut doc = Document(header: Header(title: 5, sub: 1), body: Body(n: 3))
    example(&mut doc)
}
