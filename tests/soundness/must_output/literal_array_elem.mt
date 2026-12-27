-- Integer literals in an array take their type from the annotation (rule 26).
fn main() -> u32 {
    v: [usize; 2] = [0, 0]
    x: usize = v[0]
    if x == 0 { 0 } else { 1 }
}
