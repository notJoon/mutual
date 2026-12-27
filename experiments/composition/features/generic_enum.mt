enum Opt<t> { Some(t), None }
fn unwrap_or<t>(o: Opt<t>, d: t) -> t = match o {
    Some(x) -> x
    None -> d
}
fn main() -> u32 = unwrap_or(Some(42), 0)
