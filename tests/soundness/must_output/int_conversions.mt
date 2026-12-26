fn count(n: usize) -> u64 { widen(n) }
fn main() -> u64 {
    a: u8 = 200
    b: u32 = widen(a)
    c: i64 = widen(b)
    big: u64 = 5000000000
    d: u32 = wrap(big)
    e: Option<u8> = narrow(b)
    f: Option<u16> = narrow(big)
    g: i8 = wrap(a)
    m: i32 = -5
    h: Option<u32> = narrow(m)
    k: u32 = wrap(m)
    s1: u64 = match e { Some(x) -> widen(x); None -> 0 }
    s2: u64 = match f { Some(_) -> 1; None -> 2 }
    s3: u64 = match h { Some(_) -> 1; None -> 4 }
    gg: i64 = widen(g)
    kk: u64 = widen(k)
    count(7) + widen(d) + s1 + s2 + s3 + wrap(c) + wrap(gg + 100) + (kk - 4294967200)
}
