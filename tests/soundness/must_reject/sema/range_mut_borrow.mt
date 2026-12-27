fn main() -> u32 {
 n: u32 = 6
 mut s: u32 = 0
 for &mut i in 0..n { *i += 1; s += 1 }
 s
}
