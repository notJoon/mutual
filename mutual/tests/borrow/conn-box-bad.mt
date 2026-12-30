// A shared connection cannot give up its box.
enum Conn { Idle(Box<i32>), Busy(Box<i32>, i32) }

fn step(c: &Conn) {
    match *c {
        Idle(b) -> print(b),
        Busy(b, _) -> print(b)
    }
}
