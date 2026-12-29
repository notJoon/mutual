enum Tree<a> { Leaf, Node(Box<Tree<a>>, a, Box<Tree<a>>) }

fn insert<a: Ord>(t: Box<Tree<a>>, x: a) -> Box<Tree<a>> {
  match unbox(t) {
    Leaf -> box(Node(box(Leaf), x, box(Leaf)))
    Node(l, v, r) if x < v -> box(Node(insert(l, x), v, r))
    Node(l, v, r) -> box(Node(l, v, insert(r, x)))
  }
}

fn visit(t: Box<Tree<i32>>) {
  match unbox(t) {
    Leaf -> ()
    Node(l, v, r) -> { visit(l); print(v); visit(r) }
  }
}

fn main() {
  visit(insert(insert(insert(box(Leaf), 4i32), 2), 7))
}
