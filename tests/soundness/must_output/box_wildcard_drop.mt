enum T { Nil, Node(u32, Box<T>, Box<T>) }
fn relink(t: T) -> T {
    match t {
        Nil -> Nil
        Node(v, a, _) -> Node(v, a, box(Nil))
    }
}
fn count(t: T) -> u32 {
    match t {
        Nil -> 0
        Node(v, a, b) -> 1 + count(unbox(a)) + count(unbox(b))
    }
}
fn main() -> u32 {
    mut acc: u32 = 0
    mut i: u32 = 0
    while i < 10 { acc := acc + count(relink(Node(i, box(Nil), box(Nil)))); i := i + 1 }
    acc
}
