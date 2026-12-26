fn bump(xs: &mut [u32; 4], i: usize) { (*xs)[i] := (*xs)[i] + 10 }
fn main() -> u32 {
    mut a: [u32; 4] = [1, 2, 3, 4]
    mut i: usize = 0
    while i < 4 { bump(&mut a, i); i := i + 1 }
    a[0] + a[3]
}
