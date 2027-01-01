// `..p` moves a field the literal leaves out.
struct P {
    a: Box<u8>,
    b: Box<u8>
}

fn main() {
    p = P { a: box(1u8), b: box(2u8) }
    q = P { a: box(3u8), ..p }
    print(unbox(p.b))
}
