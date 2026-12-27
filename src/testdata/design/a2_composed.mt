-- rejects borrow_conflict
struct Header { title: u32, sub: u32 }
struct Body { n: u32 }
struct Document { header: Header, body: Body }
fn show(t: &u32) -> u32 { *t }
fn header(d: &Document) -> &Header { &d.header }
fn text(h: &Header) -> &u32 from h.title { &h.title }
fn clr(t: &mut u32) { *t := 0 }
fn example(d: &mut Document) -> u32 {
    t = text(header(&*d))
    clr(&mut d.header.title)
    show(t)
}
fn main() -> u32 {
    mut doc = Document(header: Header(title: 5, sub: 1), body: Body(n: 3))
    example(&mut doc)
}
