-- pair: EB
-- expect: 42
enum List { Nil, Cons(u32, Box<List>) }
fn head(l: &List) -> u32 {
    match *l {
        Nil -> 0
        Cons(h, _) -> h
    }
}
fn main() -> u32 {
    a = Cons(2, box(Nil()))
    b = Cons(40, box(a))
    match b {
        Nil -> 0
        Cons(h, t) -> h + head(&*t)
    }
}
