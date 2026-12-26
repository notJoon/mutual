fn greeting() -> &str { "hello" }
fn count(s: &str, c: u8) -> u32 {
    b = bytes(s)
    mut n: u32 = 0
    mut i: usize = 0
    while i < b.len() {
        if b[i] == c { n += 1 }
        i += 1
    }
    n
}
fn digits(s: &str) -> u64 {
    b = bytes(s)
    mut v: u64 = 0
    mut i: usize = 0
    while i < b.len() {
        v := v * 10 + widen(b[i] - 48)
        i += 1
    }
    v
}
fn main() -> u64 {
    g = greeting()
    l: u64 = widen(g.len())
    widen(count("a banana", 97)) * 1000 + l * 100000 + digits("42")
}
