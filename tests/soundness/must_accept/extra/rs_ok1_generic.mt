type W<a>(v: a)
fn unwrap<a>(w: W<a>) -> a { w.v }
fn main() -> u32 { unwrap(W(v: 7)) }
