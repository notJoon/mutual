-- pair: EB
-- expect: 42
enum List { Nil, Cons(u32, Box<List>) }
fn sum(l: List, acc: u32) -> u32 {
    match l {
        Nil -> acc
        Cons(h, t) -> sum(unbox(t), acc + h)
    }
}
fn main() -> u32 {
    a = Cons(2, box(Nil()))
    b = Cons(40, box(a))
    sum(b, 0)
}
