enum Opt { Some(u32), None }
fn get(o: Opt) -> u32 = match o {
    Some(x) -> x
    None -> 0
}
fn main() -> u32 = get(Some(42))
