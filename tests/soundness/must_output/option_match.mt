fn pick(o: Option<u16>) -> u16 { match o { Some(v) -> v; None -> 7 } }
fn main() -> u16 {
 a: Option<u16> = Some(3)
 b: Option<u16> = None
 pick(a) * 10 + pick(b)
}
