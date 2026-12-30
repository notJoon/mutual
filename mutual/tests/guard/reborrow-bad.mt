// A guard cannot exclusively reborrow the view the subject goes through.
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
            s = &mut *r
            s.b := 9
            true
        } -> x
        _ -> 0
    }
}

fn main() {
    mut p = P { a: 1, b: 2 }
    print(f(&mut p))
}
