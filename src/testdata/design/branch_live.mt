-- returns 1
struct D { a: u32 }
fn get(d: &D) -> &u32 { &d.a }
fn test(flag: bool) -> u32 {
    mut x = D(a: 1)
    t = get(&x)
    if flag { x.a := 9; x.a } else { *t }
}
fn main() -> u32 { test(false) }
