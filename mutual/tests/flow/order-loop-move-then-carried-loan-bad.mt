// The first visit of the loop body fails at the borrow of moved `b`, before the fixpoint finds the carried loan.
fn main() {
  mut a = box(1u8)
  mut b = box(2u8)
  mut keep = &a
  mut i = 0u8
  while i < 2 {
    c = b
    print(*keep)
    keep := &b
    i := i + 1
  }
}
