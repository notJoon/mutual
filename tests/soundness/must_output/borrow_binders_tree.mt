enum Tree { Nil, Node(Box<Tree>, u32, Box<Tree>) }
fn sum(t: &Tree) -> u32 {
    match *t {
        Nil -> 0
        Node(&l, &k, &r) -> sum(&**l) + *k + sum(&**r)
    }
}
fn bump(t: &mut Tree) {
    match *t {
        Nil -> {}
        Node(&mut l, &mut k, &mut r) -> { *k := *k + 1; bump(&mut **l); bump(&mut **r) }
    }
}
fn main() -> u32 {
    mut t = Node(box(Node(box(Nil), 1, box(Nil))), 2, box(Node(box(Nil), 3, box(Nil))))
    bump(&mut t)
    s = sum(&t)
    match t { Node(&a, &k, &b) -> s * 10 + *k; Nil -> 0 }
}
