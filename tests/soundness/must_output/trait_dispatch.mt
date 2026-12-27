trait Size<t> { fn size(x: &t) -> u32 }
instance Size<u32> { fn size(x: &u32) -> u32 = 4 }
instance Size<i32> { fn size(x: &i32) -> u32 = 1 }
struct W<a> { v: a }
instance<a> Size<W<a>> { fn size(x: &W<a>) -> u32 = 100 }
fn total<t: Size>(x: &t, n: u32) -> u32 = x.size() * n
fn main() -> u32 {
    a: u32 = 0
    b: i32 = 0
    w = W(v: b)
    total(&a, 1) + total(&b, 10) + total(&w, 2)
}
