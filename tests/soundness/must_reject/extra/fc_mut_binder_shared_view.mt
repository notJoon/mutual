enum Msg { Num(u32), Nil }
fn f(m: &Msg) -> u32 { match *m { Num(&mut v) -> { *v := 9; *v }; Nil -> 0 } }
fn main() -> u32 { m = Num(1); f(&m) }
