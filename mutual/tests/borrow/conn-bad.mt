// Every normal path must refill the connection.
enum Conn { Idle(i32), Busy(i32, i32) }

fn step(c: &mut Conn, k: bool) {
    old = *c
    if k {
        *c := old
    }
}
