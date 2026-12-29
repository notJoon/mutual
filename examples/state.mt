enum Conn { Idle(i32), Busy(i32, i32) }

fn step(c: Conn) -> Conn {
  match c {
    Idle(b) -> Busy(b, 0)
    Busy(b, _) -> Idle(b)
  }
}

fn main() {
  c = step(Idle(3))
  print(c)
  print(step(c))
}
