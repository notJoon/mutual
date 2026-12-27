enum E { Keep(id: u64), Drop }
fn main() -> u64 {
    e = Keep(id: 42)
    match e { Keep(id: n) -> n; Drop -> 0 }
}
