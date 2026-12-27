view struct V { r: &u32 }
fn main() -> u32 {
    g: u32 = 1
    mut v = V(r: &g)
    mut c = () -> {
        y: u32 = 7
        t = *v.r
        v.r := &y
        t
    }
    c() + c()
}
