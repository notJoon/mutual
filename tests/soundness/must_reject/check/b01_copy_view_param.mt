copy view struct W { r: &u32, n: u32 }
fn f(w: W) -> &u32 {
    &w.n
}
fn main() -> u32 {
    x: u32 = 1
    r = f(W(r: &x, n: 7))
    *r
}
