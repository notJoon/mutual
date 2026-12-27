-- pair: EV
-- expect: 42
enum Opt { Some(u32), None }
fn get(o: &Opt, d: &u32) -> &u32 from o, d {
    match o {
        Some(&x) -> x
        None -> d
    }
}
fn main() -> u32 {
    a = Some(40)
    b: Opt = None
    d: u32 = 2
    x = *get(&a, &d)
    y = *get(&b, &d)
    x + y
}
