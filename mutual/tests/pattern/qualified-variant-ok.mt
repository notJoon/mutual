// `Enum::Variant` names a variant in expressions and patterns, and `T::f` still names a method.
enum Tree { Leaf, Node(Box<Tree>, u8, Box<Tree>) }

impl Tree {
    fn leaf() -> Tree { Tree::Leaf }
}

fn sum(t: Tree) -> u8 {
    match t {
        Tree::Leaf -> 0,
        Tree::Node(l, v, r) -> sum(unbox(l)) + v + sum(unbox(r)),
    }
}

fn main() {
    t = Tree::Node(box(Tree::leaf()), 1, box(Tree::Node(box(Leaf), 2, box(Tree::Leaf))))
    if let Option::Some(Tree::Node(_, v, _)) = Some(t) { print(v) }
    print(sum(Tree::Node(box(Leaf), 3, box(Leaf))))
}
