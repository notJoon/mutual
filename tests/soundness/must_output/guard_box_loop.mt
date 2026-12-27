-- expect: 6
enum T { A(Box<u32>), B }
fn main() -> u32 {
  mut i: u32 = 0
  mut acc: u32 = 0
  while i < 3 {
    t = A(box(i))
    acc := acc + match t { A(b) if i > 100 -> unbox(b); A(b) -> unbox(b) + 1; B -> 0 }
    i := i + 1
  }
  acc
}
