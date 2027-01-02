// Borrowing a moved value is reported at the borrow, not at the later write it blocks.
struct S { a: u32 }

fn main() {
  mut x = S { a: 1 }
  y = x
  r = &x
  x := S { a: 2 }
  print((*r).a)
  print(y.a)
}
