enum WEnum { W(u32) }
fn main() -> u32 {
    w = W(1)
    W(&mut v) = w
    *v := 5
    W(x) = w
    x
}
