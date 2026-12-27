struct B { v: u32 }
view struct W { r: &mut B }
fn eat(b: B) -> u32 { B(v: n) = b; n }
fn steal(w: W) -> u32 { b = *w.r; eat(b) }
fn main() -> u32 {
    mut x = B(v: 1)
    n = steal(W(r: &mut x))
    n + eat(x)
}
