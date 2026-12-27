enum Msg { Num(u32), Nil }
fn main() -> u32 {
    mut b: Box<Msg> = box(Num(1))
    x = match *b { Num(&v) -> *v + 1; Nil -> 0 }
    match *b { Num(&mut v) -> { *v := 10 }; Nil -> {} }
    y = match *b { Num(&v) -> *v; Nil -> 0 }
    x * 100 + y
}
