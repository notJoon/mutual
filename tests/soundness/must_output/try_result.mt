fn inc(v: Result<u32, u32>) -> Result<Box<u32>, u32> {
    x = v?
    Ok(box(x + 1))
}
fn value(v: Result<Box<u32>, u32>) -> u32 = match v { Ok(x) -> unbox(x); Err(e) -> e }
fn main() -> u32 = value(inc(Ok(41))) + value(inc(Err(7)))
