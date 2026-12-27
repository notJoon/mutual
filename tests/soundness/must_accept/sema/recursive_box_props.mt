enum J { Z, A(Box<J>, Box<J>, Box<J>) }
fn f(n: u32) -> J { if n == 0 { Z } else { f(n - 1) } }
fn main() -> u32 = 0
