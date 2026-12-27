-- pair: EOB
-- expect: 42
enum Msg { Num(u32), Nil }
fn fill(p: &out Msg, v: u32) {
    *p := Num(v)
}
fn main() -> u32 {
    mut b: Box<Msg> = box(Nil)
    fill(&out *b, 42)
    match *b {
        Num(v) -> v
        Nil -> 0
    }
}
