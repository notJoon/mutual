struct Leaf {
    v: u32,
}
struct Node {
    head: Box<Leaf>,
    extra: u32,
}
fn bump(n: &mut Node) {
    n.head.v += n.extra
}
fn run() -> u32 {
    let mut n = Node {
        head: Box::new(Leaf { v: 2 }),
        extra: 20,
    };
    bump(&mut n);
    bump(&mut n);
    n.head.v
}

fn main() {
    println!("{}", run());
}
