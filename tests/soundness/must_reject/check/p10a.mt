struct N { val: u32, next: Box<N> }
fn f(head: &mut N, nb: Box<N>, k: u32) -> u32 {
  mut cur: &mut N = &mut *head
  mut i: u32 = 0
  while i < k { cur := &mut *cur.next; i := i + 1 }
  a: &mut u32 = &mut cur.val
  head.next.next := nb
  *a
}
fn main() -> u32 = 0
