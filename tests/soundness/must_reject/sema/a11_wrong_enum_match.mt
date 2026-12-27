enum A { A1, A2 }
enum B { B1, B2 }
fn f(a: A) -> u32 {
    match a {
        B1 -> 1
        B2 -> 2
    }
}
fn main() -> u32 = f(A2)
