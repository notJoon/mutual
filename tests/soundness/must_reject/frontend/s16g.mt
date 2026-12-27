fn outer<t>(x: t) -> u32 {
  fn inner<u>(a: u, b: t) -> u = b
  inner(5, 9)
}
fn main() -> u32 = outer(true)
