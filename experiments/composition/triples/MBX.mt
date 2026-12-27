-- pair: MBX
-- expect: 47
pub struct Node { pub hits: u32, pub val: u32 }
pub fn val_of(n: &mut Node) -> &mut u32 from n.val = &mut n.val
fn add(x: &mut u32, k: u32) {
    *x := *x + k
}
fn main() -> u32 {
    mut b = box(Node(hits: 0, val: 40))
    r = val_of(&mut *b)
    add(&mut r, 2)
    add(&mut r, 4)
    b.hits := b.hits + 1
    b.val + b.hits
}
