enum E { K(x: u32, y: u32), Empty }
fn f(e: E) -> u32 = match e { K(x: a, b) -> a + b; Empty -> 0 }
