-- Every arm diverges, so the match type is free.
type E = A | B
fn main() -> u32 {
    e = B
    loop {
        match e {
            A -> continue
            B -> break 1
        }
    }
}
