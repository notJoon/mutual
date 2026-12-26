struct Cell {
    v: Box<u32>,
}
fn add(c: Cell, n: u32) -> Cell {
    let Cell { v: mut b } = c;
    *b += n;
    Cell { v: b }
}
fn close(c: Cell) -> u32 {
    let Cell { v: b } = c;
    *b
}
fn run() -> u32 {
    let c = Cell { v: Box::new(30) };
    let c = add(c, 12);
    close(c)
}

fn main() {
    println!("{}", run());
}
