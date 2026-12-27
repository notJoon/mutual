enum E { Item(u32), Empty }
impl E {
    fn make() -> Self = Self.Item(42)
    fn get(&self) -> u32 = match *self { Self.Item(n) -> n; Self.Empty -> 0 }
    fn forward(&self) -> u32 { become self.get() }
}
fn main() -> u32 {
    make: fn (() -> E) = E.make
    e = make()
    e.forward()
}
