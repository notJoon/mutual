fn main() -> u32 {
  mut a: [u32; 70000] = [0; 70000]
  i: usize = 69999
  j: usize = 69999 - 65536
  a[j] := 9
  a[i] := 5
  a[j]
}
