fn sum(a: &[u64]) -> u64 {
    mut s: u64 = 0
    mut i: usize = 0
    while i < a.len() { s := s + a[i]; i := i + 1 }
    s
}
fn main() -> u64 {
    mut a: [u64; 8] = [3; 8]
    a[2] := 10
    b: [u8; 4] = [0; 4]
    mut c = [1; 3]
    c[0] := 300
    d: [(u32, bool); 2] = [(1, true); 2]
    e: [[u32; 3]; 2] = [[2; 3]; 2]
    one: [u16; 1] = [5]
    sum(&a) + c[0] + c[1]
}
