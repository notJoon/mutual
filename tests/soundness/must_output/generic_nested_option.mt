struct W<t> { o: Option<t>, after: u8 }
fn get(w: &W<u8>) -> u64 = match w.o { Some(v) -> widen(v) + widen(w.after) * 1000; None -> 0 }
fn main() -> u64 {
    v: u8 = 42
    w: W<u8> = W(o: Some(v), after: 7)
    get(&w)
}
