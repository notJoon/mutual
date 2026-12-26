enum Op {
    Add(u32),
    Double,
}
struct M {
    acc: u32,
    op: Op,
}
fn apply(dst: &mut u32, op: &Op) {
    match *op {
        Op::Add(n) => *dst += n,
        Op::Double => *dst *= 2,
    }
}
fn run() -> u32 {
    let mut m = M {
        acc: 1,
        op: Op::Add(20),
    };
    let acc = &mut m.acc;
    apply(&mut *acc, &m.op);
    m.op = Op::Double;
    apply(&mut m.acc, &m.op);
    m.acc
}

fn main() {
    println!("{}", run());
}
