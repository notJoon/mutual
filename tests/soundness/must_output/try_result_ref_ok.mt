fn pick(r: Result<&u32, u32>) -> Result<&u32, u32> {
    v = r?
    Ok(v)
}

fn main() -> u32 {
    x: u32 = 42
    a = match pick(Ok(&x)) { Ok(p) -> *p; Err(e) -> e }
    b = match pick(Err(7)) { Ok(p) -> *p; Err(e) -> e }
    a + b
}
