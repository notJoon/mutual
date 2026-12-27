-- rejects borrow_conflict
struct Header { title: u32, sub: u32 }
struct Body { n: u32 }
struct Document { header: Header, body: Body }
fn show(t: &u32) -> u32 { *t }
fn title(d: &Document) -> &u32 { &d.header.title }
fn normalize(b: &mut Body) { b.n := 0 }
fn example(d: &mut Document) -> u32 {
    body = &mut d.body
    t = title(&*d)
    normalize(&mut body)
    show(t)
}
fn main() -> u32 {
    mut doc = Document(header: Header(title: 5, sub: 1), body: Body(n: 3))
    example(&mut doc)
}
