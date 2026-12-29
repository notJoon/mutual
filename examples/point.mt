struct P { x: i32, y: bool }

impl P {
  fn pair(self) -> (i32, bool) { (self.x, self.y) }
}

fn main() {
  mut p = P { y: true, x: 1 }
  p.x := 3
  print(p)
  (x, y) = p.pair()
  print((x, y))
}
