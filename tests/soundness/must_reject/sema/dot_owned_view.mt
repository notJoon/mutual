struct P { x: u32 }
impl P {
    fn get(self) -> u32 = self.x
}
fn forward(p: &P) -> u32 = p.get()
