-- expected: check OK, run 1 (every arm diverges, so the match type is free)
-- actual: error[type_mismatch] "cannot infer the type of this expression"
enum E { A, B }
fn main() -> u32 {
    e = B
    loop {
        match e {
            A -> continue
            B -> break 1
        }
    }
}
