enum E { A(u32), B(u32) }

fn main() -> u32 {
    mut e = A(10)
    r = match e {
        A(&x) -> x
        B(&x) -> x
    }
    e := B(20)
    *r
}
