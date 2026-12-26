struct Tok {
    v: u32,
}
trait Close {
    fn close(self) -> u32;
}
impl Close for Tok {
    fn close(self) -> u32 {
        let Tok { v } = self;
        v
    }
}
fn run() -> u32 {
    let a = Tok { v: 40 };
    let b = Tok { v: 2 };
    a.close() + b.close()
}

fn main() {
    println!("{}", run());
}
