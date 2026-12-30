// Return a field of an input view.
struct P { x: u32 }

fn f(p: &P) -> &u32 {
    &p.x
}

fn main() {
    p = P { x: 1 }
    print(*f(&p))
}
