struct N { val: u32, next: Box<N> }
fn f(head: &mut N, nb: Box<N>) -> u32 {
  mut cur: &mut N = &mut *head
  cur := &mut *cur.next
  cur := &mut *cur.next
  a: &mut u32 = &mut cur.val
  head.next.next := nb
  *a
}
fn main() -> u32 = 0
