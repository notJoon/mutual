enum E { Num(u32), Nil }
fn main() -> u32 {
    b: Box<E> = box(Num(4))
    x = match *b { Num(v) -> v; Nil -> 0 }
    y = match *b { Num(v) -> v; Nil -> 0 }
    x + y
}
