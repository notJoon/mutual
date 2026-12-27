-- pair: EOB_bad
-- expect: reject
-- why: The boxed enum is overwritten through &out while the match arm still holds a view of its payload.
enum Msg { Num(u32), Nil }
fn fill(p: &out Msg, v: u32) {
    *p := Num(v)
}
fn main() -> u32 {
    mut b: Box<Msg> = box(Nil)
    fill(&out *b, 42)
    match *b {
        Num(&v) -> {
            fill(&out *b, 0)
            *v
        }
        Nil -> 0
    }
}
