fn main() -> u64 {
    b = bytes("a\n\"z")
    c: char = '\n'
    x: u8 = b[1]
    q: u8 = b[2]
    y: u64 = widen(x)
    z: u64 = widen(q)
    y * 1000 + z * 10 + widen(b.len()) + (if c == '\n' { 0 } else { 5 })
}
