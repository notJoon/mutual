enum E { A, B(u32) }
fn main() -> u32 {
    mut e = B(1)
    match e {
        A -> 0
        B(&mut x) -> { r = &e; *x := 5; 0 }
    }
}
