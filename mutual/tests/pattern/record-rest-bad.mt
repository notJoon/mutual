// `..` drops the unlisted fields of a temporary, and a linear field cannot be dropped.
linear struct Tx { id: u8 }
linear struct P { a: u8, t: Tx }

fn main() {
    match (P { a: 1, t: Tx { id: 2 } }) { P { a, .. } -> print(a) }
}
