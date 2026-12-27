enum T { A(Box<u32>), B }
fn f(t: T, c: bool) -> u32 {
    match t {
        A(b) if c -> *b
        A(b) -> *b + 1
        B -> 0
    }
}
fn main() -> u32 { f(A(box(4)), false) }
