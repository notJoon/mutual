-- pair: PLR
-- expect: 21
linear struct Job { left: u32, done: u32 }
fn inc(x: &mut u32, k: u32) {
    *x := *x + k
}
fn run(j: Job) -> u32 {
    Job(left: left, done: done) = j
    if left == 0 {
        done
    } else {
        mut p = Pairs(a: left, b: done)
        rd = &mut p.b
        inc(&mut p.a, 0)
        inc(&mut rd, p.a)
        become run(Job(left: p.a - 1, done: p.b))
    }
}
struct Pairs { a: u32, b: u32 }
fn main() -> u32 = run(Job(left: 6, done: 0))
