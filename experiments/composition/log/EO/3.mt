-- pair: EO
-- expect: 42
enum Opt { Some(u32), None }
fn init(p: &out Opt, n: u32) {
    if n > 0 {
        *p := Some(n)
    } else {
        *p := None
    }
}
fn main() -> u32 {
    mut o = None
    init(&out o, 42)
    match o {
        Some(x) -> x
        None -> 0
    }
}
