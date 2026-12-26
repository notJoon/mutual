-- returns 1
type D(a: u32)
get(d: &D) -> &u32 { &d.a }
test(flag: bool) -> u32 {
    mut x = D(a: 1)
    t = get(&x)
    if flag { x.a := 9; x.a } else { *t }
}
main() -> u32 { test(false) }
