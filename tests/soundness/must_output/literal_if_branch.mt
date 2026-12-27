-- A literal branch unifies with the other branch's integer type.
fn main() -> u32 {
    a: usize = 1
    s = if a == 0 { a } else { 0 }
    y: usize = s
    if y == 0 { 0 } else { 1 }
}
