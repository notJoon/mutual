// Arguments may read through the receiver view and rebind other views before the call.
struct C { n: i32 }

impl C {
    fn set(&mut self, v: i32) { self.n := v }
}

fn main() {
    mut a = C { n: 1 }
    mut b = C { n: 2 }
    mut v = &mut a
    mut w = &mut b
    print(w.n)
    v.set({
        w := &mut b
        v.n + w.n
    })
    print(a)
}
