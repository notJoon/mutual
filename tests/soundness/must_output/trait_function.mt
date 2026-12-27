trait Conv<b> { fn conv(&self, y: &b) -> u32 }
instance Conv<u8> for u32 { fn conv(&self, y: &u8) -> u32 = 1 }
instance Conv<u16> for u32 { fn conv(&self, y: &u16) -> u32 = 2 }
fn main() -> u32 {
  x: u32 = 0
  y: u16 = 0
  conv(&x, &y)
}
