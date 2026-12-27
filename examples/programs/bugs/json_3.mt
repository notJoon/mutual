-- expected: run: 3. actual: `unsupported_feature: binding or matching this pattern is not
-- implemented` (also `&mut k`), so a Box tree cannot be traversed by view.
enum T { L(u32), N(Box<T>, u32) }
fn f(t: &T) -> u32 { match *t { L(v) -> v
    N(&k, v) -> v + f(&*k) } }
fn main() -> u32 { a = N(box(L(1)), 2)
    f(&a) }
