struct Wrap<T> {
    v: T,
    n: u32,
}
trait Count {
    fn count(&self) -> u32;
}
impl<T> Count for Wrap<T> {
    fn count(&self) -> u32 {
        self.n
    }
}
fn run() -> u32 {
    let a = Wrap { v: true, n: 40 };
    let b = Wrap { v: 7, n: 2 };
    a.count() + b.count()
}

fn main() {
    println!("{}", run());
}
