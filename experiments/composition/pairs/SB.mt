-- pair: SB
-- expect: 42
struct Leaf { v: u32 }
struct Node { head: Box<Leaf>, extra: u32 }
fn bump(n: &mut Node) {
    n.head.v := n.head.v + n.extra
}
fn main() -> u32 {
    mut n = Node(head: box(Leaf(v: 2)), extra: 20)
    bump(&mut n)
    bump(&mut n)
    n.head.v
}
