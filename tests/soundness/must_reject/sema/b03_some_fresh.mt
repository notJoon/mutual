fn get(o: Option<bool>) -> u64 {
    match o {
        Some(x) -> x
        None -> 0
    }
}
fn main() -> u64 = get(Some(true))
