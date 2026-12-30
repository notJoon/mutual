// A guard may write a place disjoint from the match subject.
struct P {
    a: u8,
    b: u8
}

fn bump(r: &mut u8) {
    *r := *r + 1
}

fn main() {
    mut p = P { a: 1, b: 2 }
    match p.a {
        x if {
            p.b := 3
            true
        } -> print(x)
        _ -> ()
    }
    print(p.b)
}
