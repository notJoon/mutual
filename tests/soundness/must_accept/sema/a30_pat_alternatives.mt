fn f(x: u32) -> u32 {
    match x { 1 | 2 -> 1; _ -> 0 }
}
fn main() -> u32 = f(1)
