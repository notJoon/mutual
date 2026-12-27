-- pair: LB
-- expect: 42
linear struct Cell { v: Box<u32> }
fn add(c: Cell, n: u32) -> Cell {
    Cell(v: mut b) = c
    *b := *b + n
    Cell(v: b)
}
fn close(c: Cell) -> u32 {
    Cell(v: b) = c
    *b
}
fn main() -> u32 {
    c = Cell(v: box(30))
    c = add(c, 12)
    close(c)
}
