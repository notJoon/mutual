-- rejects borrow_conflict
choose(a: &u32, b: &u32, flag: bool) -> &u32 { if flag { a } else { b } }
example(flag: bool) -> u32 {
    mut a: u32 = 1
    mut b: u32 = 2
    t = choose(&a, &b, flag)
    a := 3
    *t
}
