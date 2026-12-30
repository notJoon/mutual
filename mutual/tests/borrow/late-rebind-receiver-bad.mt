// A receiver view cannot be rebound by an argument before its exclusive borrow is formed.
struct C { n: i32 }

impl C {
    fn set(&mut self, v: i32) { self.n := v }
}

fn main() {
    mut a = C { n: 1 }
    mut b = C { n: 2 }
    mut v = &mut a
    v.set({
        v := &mut b
        9
    })
    print(a)
    print(b)
}
