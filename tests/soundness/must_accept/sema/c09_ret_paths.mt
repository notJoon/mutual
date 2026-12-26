fn f(c: bool) -> u32 {
    match c { true -> return 1; false -> return 2 }
}
fn g() -> u32 { loop { return 1 } }
fn main() -> u32 = f(true)
