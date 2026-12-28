struct P { x:u32 }
trait Read { fn read(&self) -> u32 }
impl Read for P { fn read(&self) -> u32 = 42 }
impl Read for Box<P> { fn read(&self) -> u32 = 7 }
trait Get where Self: Read { fn get(&self) -> u32 }
impl<t: Read> Get for t { fn get(&self) -> u32 = read(self) }
fn main() -> u32 { p = box(P(41)); p.get() }
