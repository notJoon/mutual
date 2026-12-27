fn inc(v: Option<u8>) -> Option<u32> {
    x = v?
    n: u32 = widen(x)
    Some(n + 1)
}
fn value(v: Option<u32>) -> u32 = match v { Some(x) -> x; None -> 100 }
fn main() -> u32 = value(inc(Some(41))) + value(inc(None))
