linear struct Outer { b: Box<u8> }

fn main() {
    mut o = Outer { b: box(1u8) }
    r = &mut o.b
    old = *r
    *r := box(2u8)
    Outer { b } = o
    print(unbox(old))
}
