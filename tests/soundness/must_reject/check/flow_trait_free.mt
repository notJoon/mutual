struct Pair { a: u32 }
trait See { fn inspect(&self, dst: &mut &u32, src: &u32) }
instance See for Pair { fn inspect(&self, dst: &mut &u32, src: &u32) {} }
fn main() -> u32 {
    p = Pair(1)
    mut x: u32 = 1
    y: u32 = 42
    mut v: &u32 = &y
    inspect(&p, &mut v, &x)
    x := 9
    *v
}
