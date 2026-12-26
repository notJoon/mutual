enum Job {
    Pending(u32),
    Done(u32),
}
fn step(j: Job) -> Job {
    match j {
        Job::Pending(n) => Job::Done(n + 2),
        Job::Done(n) => Job::Done(n),
    }
}
fn finish(j: Job) -> u32 {
    match j {
        Job::Pending(n) => n,
        Job::Done(n) => n,
    }
}
fn run() -> u32 {
    let j = Job::Pending(40);
    let j = step(j);
    let j = step(j);
    finish(j)
}

fn main() {
    println!("{}", run());
}
