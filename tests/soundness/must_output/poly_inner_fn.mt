struct P { x:u32 }
trait Read { fn read(&self) -> u32 }
instance Read for P { fn read(&self) -> u32 = 42 }
instance Read for Box<P> { fn read(&self) -> u32 = 7 }
fn get<t: Read>(s:&t) -> u32 = read(s)
fn main() -> u32 { p = box(P(41)); get(&p) }
