struct P { x:u32 }
trait Read<t> { fn read(s: &t) -> u32 }
instance Read<P> { fn read(s: &P) -> u32 = 42 }
instance Read<Box<P>> { fn read(s: &Box<P>) -> u32 = 7 }
fn get<t: Read>(s:&t) -> u32 = read(s)
fn main() -> u32 { p = box(P(41)); get(&p) }
