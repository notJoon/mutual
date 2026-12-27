fn id<t>(x: t) -> t = x
fn main() -> u32 {
  b = box(())
  c = *b
  d = id(b)
  e: Box<()> = box(c)
  3
}
