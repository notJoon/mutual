type W<a>(v: a)
fn f(x: &u32) -> u32 {
    w: W<&u32> = W(v: x)
    0
}
fn g(w: W<&u32>) -> u32 = 0
fn h() -> Option<Box<&u32>> = None
fn main() -> u32 { 0 }
