-- pair: MLX
-- expect: 45
pub linear struct Acct { pub bal: u32, pub fee: u32 }
pub fn bal_of(a: &mut Acct) -> &mut u32 from a.bal = &mut a.bal
fn add(x: &mut u32, k: u32) {
    *x := *x + k
}
fn close(a: Acct) -> u32 {
    Acct(bal: bal, fee: fee) = a
    bal + fee
}
fn main() -> u32 {
    mut a = Acct(bal: 40, fee: 2)
    r = bal_of(&mut a)
    add(&mut r, 3)
    close(a)
}
