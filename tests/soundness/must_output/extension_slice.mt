trait PushAt { fn push_at(&mut self, n: usize) }
instance PushAt for [usize] { fn push_at(&mut self, n: usize) { self[0] := n } }
fn store(v: &mut [usize]) { v.push_at(v.len()) }
fn main() -> usize {
    mut a: [usize; 3] = [0, 0, 0]
    store(&mut a)
    a[0]
}
