enum Msg { Num(u32), Nil }
fn reset(m: &mut Msg) -> bool { *m := Nil; true }
fn main() -> u32 {
    mut m = Num(3)
    match m {
        Num(&v) if reset(&mut m) -> *v
        _ -> 0
    }
}
