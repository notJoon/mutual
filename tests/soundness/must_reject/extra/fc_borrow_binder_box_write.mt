enum Msg { Num(u32), Nil }
fn main() -> u32 {
    mut b: Box<Msg> = box(Num(1))
    match *b {
        Num(&v) -> { *b := Nil; *v }
        Nil -> 0
    }
}
