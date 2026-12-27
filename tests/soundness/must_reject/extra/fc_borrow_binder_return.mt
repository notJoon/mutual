enum E { A, B(u32) }
fn get(e: &E) -> &u32 from e { match *e { B(&x) -> x; A -> panic() } }
fn main() -> u32 {
    mut e = B(4)
    r = get(&e)
    e := A
    *r
}
