fn digit(c: char) -> u32 {
    match c { '0' -> 0; '1' -> 1; '2' -> 2; '3' -> 3; '4' -> 4; '5' -> 5; '6' -> 6; '7' -> 7; '8' -> 8; '9' -> 9; _ -> 99 }
}
fn ws(c: char) -> bool { match c { ' ' | '\n' | '\t' -> true; _ -> false } }
fn main() -> u32 {
    s: [char; 6] = [' ', '4', '2', 'x', '\n', '7']
    mut n: u32 = 0
    mut w: u32 = 0
    mut i: usize = 0
    while i < s.len() {
        if ws(s[i]) { w := w + 1 } else if s[i] >= '0' and s[i] <= '9' { n := n * 10 + digit(s[i]) }
        i := i + 1
    }
    n * 10 + w
}
