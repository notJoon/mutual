// An argument that moves the whole receiver leaves nothing to borrow.
struct C { n: i32 }

impl C {
    fn set(&mut self, v: i32) { self.n := v }
}

fn main() {
    mut c = C { n: 1 }
    c.set({
        d = c
        2
    })
}
