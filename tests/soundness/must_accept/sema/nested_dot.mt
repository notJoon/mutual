struct P { v: u64 }
impl P {
    fn add(&self, n: u64) -> u64 = self.v + n
}
trait Keep { fn keep(&self, n: Self) -> Self }
instance<t: Copy> Keep for t { fn keep(&self, n: Self) -> Self = n }

fn main() -> u64 {
    b = box(P(1))
    x: u64 = 0
    c = box(x)
    y: u64 = c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(c.keep(1 + 2))))))))))))))))))))))))))))))))
    b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(b.add(y))))))))))))))))))))))))))))))))))))))))))))))))))))))))))))))))
}
