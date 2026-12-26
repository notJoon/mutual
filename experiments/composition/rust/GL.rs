struct W<T> {
    v: T,
}
fn open<T>(w: W<T>) -> T {
    let W { v } = w;
    v
}
fn run() -> u32 {
    let a = W { v: 40 };
    let b = W { v: true };
    let n = open(a);
    if open(b) {
        n + 2
    } else {
        0
    }
}

fn main() {
    println!("{}", run());
}
