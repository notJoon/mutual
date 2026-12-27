-- pair: SOW_bad
-- expect: reject
-- why: The &out callee leaves the place unfilled on one path of each loop iteration.
struct Acc { sum: u32, count: u32 }
fn start(a: &out Acc) {
    *a := Acc(sum: 0, count: 0)
}
fn next(i: u32, res: &out u32) {
    if i % 2 == 0 {
        *res := i * 2
    }
}
fn main() -> u32 {
    mut a = Acc(sum: 99, count: 99)
    start(&out a)
    mut i: u32 = 0
    while i < 100 {
        i := i + 1
        mut v: u32 = 0
        next(i, &out v)
        a.sum := a.sum + v
        a.count := a.count + 1
        if a.count == 5 {
            break
        }
    }
    a.sum
}
