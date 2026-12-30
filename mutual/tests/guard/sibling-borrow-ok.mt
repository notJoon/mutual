// Through a view, a guard may borrow a field disjoint from the subject.
struct P {
    a: u8,
    b: u8
}

fn bump(r: &mut u8) {
    *r := *r + 1
}

fn f(r: &mut P) -> u8 {
    match r.a {
        x if {
            bump(&mut r.b)
            true
        } -> x
        _ -> 0
    }
}

fn main() {
    mut p = P { a: 1, b: 2 }
    print(f(&mut p))
    print(p.b)
}
