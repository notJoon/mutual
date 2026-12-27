-- expected: `check` finishes instantly. actual: more than 20 s (two Box fields: 0.5 s).
-- Time grows exponentially with the number of Box fields in a recursive type.
enum J { Z, A(Box<J>, Box<J>, Box<J>) }
fn f(n: u32) -> J { if n == 0 { Z } else { f(n - 1) } }
fn main() -> u32 = 0
