// The setter reserves its receiver before the argument writes the field.
struct C { n: i32 }

impl C {
    fn set(&mut self, v: i32) { self.n := v }
}

fn main() {
    mut c = C { n: 1 }
    c.set({
        c.n := 5
        1
    })
}
