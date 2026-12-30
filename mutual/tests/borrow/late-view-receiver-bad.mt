// An exclusive view used as the receiver stays borrowed while the arguments are evaluated.
struct C { n: i32 }

impl C {
    fn set(&mut self, v: i32) { self.n := v }
}

fn main() {
    mut c = C { n: 1 }
    v = &mut c
    v.set(c.n + 1)
    print(c)
}
