// `Option<Box<u8>>` moves like its payload.
fn main() {
    o = Some(box(1u8))
    p = o
    print(o)
}
