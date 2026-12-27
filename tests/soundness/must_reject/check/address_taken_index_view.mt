fn bad(x: &u32) -> &u32 {
    mut a: [&u32; 1] = [x]
    a := [x]
    y: u32 = 9
    p = &mut a[0]
    *p := &y
    a[0]
}

fn main() -> u32 {
    x: u32 = 1
    *bad(&x)
}
