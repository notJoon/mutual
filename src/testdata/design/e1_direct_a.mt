-- rejects borrow_conflict
fn example(flag: bool) -> u32 {
    mut a: u32 = 1
    mut b: u32 = 2
    t = if flag { &a } else { &b }
    a := 3
    *t
}
