view struct Holder { src: &[u8] }
fn borrow_src(h: &Holder) -> & &[u8] = &h.src
fn main() -> usize {
    h = Holder(src: bytes("hello"))
    s = borrow_src(&h)
    s.len()
}
