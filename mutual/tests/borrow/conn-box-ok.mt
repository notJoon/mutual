// Refill the connection after the transition.
enum Conn { Idle(Box<i32>), Busy(Box<i32>, i32) }

fn step(c: &mut Conn) {
    *c := match *c {
        Idle(b) -> Busy(b, 0),
        Busy(b, _) -> Idle(b)
    }
}

fn main() {
    mut c = Idle(box(3i32))
    step(&mut c)
    print(c)
    step(&mut c)
    print(c)
}
