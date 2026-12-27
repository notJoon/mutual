fn main() -> u32 {
 mut a: [u32; 3] = [1, 2, 3]
 for x in &mut a { a[0] := 4; *x := 1 }
 a[0]
}
