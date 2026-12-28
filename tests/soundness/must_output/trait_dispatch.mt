trait Size { fn size(&self) -> u32 }
impl Size for u32 { fn size(&self) -> u32 = 4 }
impl Size for i32 { fn size(&self) -> u32 = 1 }
struct W<a> { v: a }
impl<a> Size for W<a> { fn size(&self) -> u32 = 100 }
fn total<t: Size>(x: &t, n: u32) -> u32 = x.size() * n
fn main() -> u32 {
    a: u32 = 0
    b: i32 = 0
    w = W(v: b)
    total(&a, 1) + total(&b, 10) + total(&w, 2)
}
