// `..` leaves the unlisted fields of a place in place, so `p.b` can still move.
struct P { a: u8, b: Box<u8> }

fn main() {
    p = P { a: 1, b: box(2u8) }
    match p { P { a, .. } -> print(a) }
    print(unbox(p.b))
}
