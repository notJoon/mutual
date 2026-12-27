pub struct Pair { pub left: u32, right: u32 }
trait Read<t> { fn first(p: &t) -> &u32 }
instance Read<Pair> { fn first(p: &Pair) -> &u32 = &p.left }
fn main() -> u32 {
    mut p = Pair(42, 5)
    a = first(&p)
    p.right := 0
    *a
}
