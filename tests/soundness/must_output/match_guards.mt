enum E { A(u32), B }
fn pick(e: &E, k: u32) -> u32 {
    match *e { A(&v) if *v > k -> *v; A(v) if v == k -> 100; A(_) -> 1; B -> 0 }
}
fn main() -> u32 {
    mut e = A(5)
    x = match e { A(v) if v > 3 -> v; _ -> 0 }
    e := B
    y = match e { B if x == 5 -> 7; _ -> 9 }
    pick(&A(9), 2) * 1000 + pick(&A(2), 2) + x + y
}
