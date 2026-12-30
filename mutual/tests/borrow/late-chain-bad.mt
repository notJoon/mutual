// A chained call keeps the first call's exclusive result alive while the next arguments run.
struct C { n: i32 }

impl C {
    fn set(&mut self, v: i32) -> &mut C {
        self.n := v
        self
    }
}

fn main() {
    mut c = C { n: 1 }
    c.set(2).set(c.n + 1)
    print(c)
}
