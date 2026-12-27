trait Sum { fn sum(&self) -> u64 }
instance Sum for [u64; 4] {
    fn sum(&self) -> u64 = self[0] + self[1] + self[2] + self[3]
}

fn wrap<t: Copy + Sum>(x: t) -> u64 {
    c1 = move () -> x.sum()
    c2 = move () -> c1() + c1()
    t0: u64 = 1000
    pair = (c2, t0)
    (f, tag) = pair
    f() + tag
}

fn main() -> u64 {
    arr: [u64; 4] = [10, 20, 30, 40]
    wrap(arr)
}
