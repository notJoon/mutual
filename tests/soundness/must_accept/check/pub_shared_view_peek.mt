pub view struct Reader { r: &u32 }
pub fn peek(r: &Reader) -> &u32 from r { r.r }
fn main() -> u32 {
    x: u32 = 7
    rd = Reader(r: &x)
    *peek(&rd)
}
