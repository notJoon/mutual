trait Sum<t> { fn sum(x: &t) -> u64 }
instance Sum<[u64; 4]> {
    fn sum(x: &[u64; 4]) -> u64 = x[0] + x[1] + x[2] + x[3]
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
