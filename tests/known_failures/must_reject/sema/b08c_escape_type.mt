type Holder<a>(v: a)
fn f(x: &u32) -> u32 {
    h: Holder<&u32> = Holder::<&u32>(v: x)
    0
}
fn g(v: Vec<&u32>, b: Box<&mut u32>) -> u32 { 0 }
fn main() -> u32 { 0 }
