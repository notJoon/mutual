-- returns 9
type D(a: u32, b: u32)
get(d: &D) -> &u32 { &d.a }
set(d: &mut D) { d.a := 9 }
test(d: &mut D) -> u32 {
    t = get(&*d)
    set(d)
    d.a
}
main() -> u32 { mut x = D(a: 1, b: 2); test(&mut x) }
