-- pair: EV
-- expect: 42
enum Opt { Some(u32), None }
fn get(o: &Opt, a: &u32, b: &u32) -> &u32 from a, b {
    match *o {
        Some(n) -> if n > 0 { a } else { b }
        None -> b
    }
}
fn main() -> u32 {
    p = Some(1)
    q: Opt = None
    a: u32 = 40
    b: u32 = 2
    x = get(&p, &a, &b)
    y = get(&q, &a, &b)
    *x + *y
}
