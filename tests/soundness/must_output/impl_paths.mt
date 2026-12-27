struct W<t> { v: t }
impl<t> W<t> where t: Copy {
    pub fn new(v: t) -> Self = Self(v: v)
    fn read(&self) -> t = self.v
    fn set(&mut self, v: t) { self.v := v }
    fn replace(mut self, v: t) -> Self {
        self := Self.new(v)
        self
    }
}
impl<t> W<t> {
    fn take<u>(self, unused: u) -> t {
        Self(v) = self
        v
    }
}
fn main() -> u32 {
    mut w = W.new::<u32>(1)
    W.set(&mut w, 20)
    w.set(w.read() + 1)
    n = w.read() + 21
    W.take::<u32, bool>(w.replace(n), true)
}
