-- rejects borrow_conflict
fn choose(a: &u32, b: &u32, flag: bool) -> &u32 { if flag { a } else { b } }
fn example(flag: bool) -> u32 {
    mut a: u32 = 1
    mut b: u32 = 2
    t = choose(&a, &b, flag)
    a := 3
    *t
}
