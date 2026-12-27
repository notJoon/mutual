fn sum(s: &[u8]) -> u8 {
    mut n: u8 = 0
    for x in s { n += *x }
    n
}
fn bump(a: &mut [u32]) {
    for x in a { *x += 1 }
}
fn main() -> u32 {
    mut a: [u32; 3] = [1, 2, 3]
    for x in &mut a { *x += 1 }
    bump(&mut a)
    mut n: u32 = widen(sum(bytes("AB")))
    for x in &a { n += *x }
    n
}
