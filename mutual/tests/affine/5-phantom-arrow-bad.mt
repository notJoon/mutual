// A parameter mentioned only under `->` still counts as stored,
// so `K<Box<u8>>` moves like a `Box<u8>`.
copy struct K<a> {
    f: a -> u8
}

fn main() {
    k: K<Box<u8>> = K { f: b -> unbox(b) }
    x = k
    y = k
}
