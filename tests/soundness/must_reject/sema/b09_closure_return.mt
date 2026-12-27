fn apply<f: u32 -> bool>(g: f) -> bool = g(1)
fn main() -> u32 {
    if apply(x -> { return 7 }) { 1 } else { 0 }
}
