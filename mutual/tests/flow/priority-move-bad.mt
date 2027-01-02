// A moved value read before an unrelated borrow conflict is reported first.
struct S { a: u32, b: u32 }

fn main() {
  s = S { a: 1, b: 2 }
  t = s
  print(s.a)
  mut q = S { a: 3, b: 4 }
  r = &mut q.a
  print(q.a)
  *r := 5
  print(t.b)
}
