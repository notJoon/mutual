view struct H { r: &mut u32 }
impl H {
    fn both(&mut self, q:&u32) -> u32 { *self.r := 5; *q }
}
fn main() -> u32 { mut x:u32 = 1; mut h = H(r: &mut x); r = &*h.r; h.both(r) }
