// A qualified path must name a variant of that enum.
enum Tree { Leaf, Node(Box<Tree>, u8, Box<Tree>) }

fn main() {
    match Tree::Leaf { Tree::Lef -> print(0u8), _ -> print(1u8) }
}
