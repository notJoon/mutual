enum C { R, G, B }
enum O { S(C), N }
fn f(o: O) -> u32 = match o { S(R | G) -> 1; _ -> 3 }
fn main() -> u32 = f(S(B))
