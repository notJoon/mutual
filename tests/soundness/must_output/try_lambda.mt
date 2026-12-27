fn main() -> u32 {
 f = (a: Option<u32>) -> { n = a?; Some(n + 1) }
 match f(None) { Some(x) -> x; None -> 42 }
}
