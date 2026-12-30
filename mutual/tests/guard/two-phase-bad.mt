// A call in a guard cannot activate an exclusive borrow of the subject.
struct P {
    a: u8,
    b: u8
}

fn bump(r: &mut u8) {
    *r := *r + 1
}

fn main() {
    mut n = 1u8
    match n {
        x if {
            bump(&mut n)
            true
        } -> print(x)
        _ -> ()
    }
}
