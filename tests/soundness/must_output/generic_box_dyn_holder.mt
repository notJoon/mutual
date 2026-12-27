struct BoxHolder<t> { b: Box<t>, tag: u64 }
view struct RefHolder<t: ?Escape> { r: &t, tag: u64 }

fn make_box<t>(b: Box<t>) -> BoxHolder<t> = BoxHolder(b: b, tag: 1000)
fn make_ref<t: ?Escape>(r: &t) -> RefHolder<t> from r = RefHolder(r: r, tag: 200)

fn main() -> u64 {
    k: u64 = 40
    f: Box<dyn ((() -> u64) + Escape)> = box(move () -> k + 2)
    h = make_box(f)
    r = make_ref(&*h.b)
    cb = r.r
    cb() + h.tag + r.tag
}
