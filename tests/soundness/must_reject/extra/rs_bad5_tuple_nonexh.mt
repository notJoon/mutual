fn main() -> u32 { t = (true, false); match t { (true, _) -> 1; (false, true) -> 2 } }
