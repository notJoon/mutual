pub struct Pair { pub left: u32, right: u32 }
trait Read { fn first(&self) -> &u32 }
instance Read for Pair { fn first(&self) -> &u32 = &self.left }
fn main() -> u32 {
    mut p = Pair(42, 5)
    a = first(&p)
    p.right := 0
    *a
}
