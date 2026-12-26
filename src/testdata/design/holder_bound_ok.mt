-- returns 2
view type D(a: &u32, b: u32)
pub get(d: &mut D) -> &u32 from d.b { &d.b }
main() -> u32 {
    x: u32 = 1
    mut d = D(a: &x, b: 2)
    t = get(&mut d)
    n = *t
    d.b := 9
    n
}
