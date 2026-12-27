fn outer<t>(x: t) -> t {
  fn inner<u>(a: u, b: t) -> u = a
  x
}
fn main() -> u32 = outer(1)
