fn f(v: &mut Vec<u32>) -> bool {
    v.push(true)
    v.push()
    x: u32 = v[true]
    v[0] := 1
    v.len(1, 2) == 0
}
fn main() -> u32 { 0 }
