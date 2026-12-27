trait Conv<a, b> { fn conv(x: &a, y: &b) -> u32 }
instance Conv<u32, u8> { fn conv(x: &u32, y: &u8) -> u32 = 1 }
instance Conv<u32, u16> { fn conv(x: &u32, y: &u16) -> u32 = 2 }
fn main() -> u32 {
  x: u32 = 0
  y: u16 = 0
  conv(&x, &y)
}
