// A shared method can read the receiver while the setter evaluates its argument.
struct C { n: i32 }

impl C {
    fn get(&self) -> i32 { self.n }
    fn set(&mut self, v: i32) { self.n := v }
}

fn main() {
    mut c = C { n: 1 }
    c.set(c.get() + 1)
    print(c)
}
