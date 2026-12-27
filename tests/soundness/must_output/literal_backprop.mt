-- A literal takes its type from a later use (rule 26: no default literal type).
fn main() -> u32 {
    v = 0
    x: usize = v
    if x == 0 { 0 } else { 1 }
}
