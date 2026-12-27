-- pair: EL
-- expect: 42
linear enum Job { Pending(u32), Done(u32) }
fn run(j: Job) -> Job = match j {
    Pending(n) -> Done(n + 2)
    Done(n) -> Done(n)
}
fn finish(j: Job) -> u32 = match j {
    Pending(n) -> n
    Done(n) -> n
}
fn main() -> u32 {
    j = Pending(40)
    j = run(j)
    j = run(j)
    finish(j)
}
