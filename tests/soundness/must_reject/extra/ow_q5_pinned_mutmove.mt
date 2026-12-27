pinned type N(v: u32)
fn swap(p: &mut N, q: &mut N) { t = *p; *p := *q; *q := t }
fn main() -> u32 { mut a = N(v: 1); mut b = N(v: 2); swap(&mut a, &mut b); a.v }
