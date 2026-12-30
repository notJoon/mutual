// Through a view, a guard cannot exclusively borrow the subject.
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
            bump(&mut r.a)
            true
        } -> x
        _ -> 0
    }
}

fn main() {
    mut p = P { a: 1, b: 2 }
    print(f(&mut p))
}
