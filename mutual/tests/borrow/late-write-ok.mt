// The exclusive receiver is formed after the arguments, so an argument may write the receiver first.
struct C { n: i32 }

impl C {
    fn set(&mut self, v: i32) { self.n := v }
}

fn main() {
    mut c = C { n: 1 }
    c.set({
        c.n := 5
        c.n + 1
    })
    print(c)
}
