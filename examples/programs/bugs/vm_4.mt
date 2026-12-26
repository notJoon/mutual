-- expected: run 5 (rule 30: the type of `loop` is what `break` passes)
-- actual: check OK, but the loop evaluates to () (run prints "()"; using the value,
-- e.g. `r: u32 = loop { break 5 }` then `r + 1`, gives interpreter UnsupportedOperation)
fn main() -> u32 {
    loop { break 5 }
}
