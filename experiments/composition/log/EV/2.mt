-- pair: EV
-- expect: 42
enum Pick { First, Second }
fn get(o: &Pick, a: &u32, b: &u32) -> &u32 from a, b {
    match o {
        First -> a
        Second -> b
    }
}
fn main() -> u32 {
    p = First
    q = Second
    a: u32 = 40
    b: u32 = 2
    x = get(&p, &a, &b)
    y = get(&q, &a, &b)
    *x + *y
}
