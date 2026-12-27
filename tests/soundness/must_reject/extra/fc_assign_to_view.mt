-- Storing to a whole `&out` scalar is spelled `*o := 7`; `o := 7` reports one error suggesting `*o`.
fn init(o: &out u32) {
    o := 7
}
fn main() -> u32 { mut x: u32 = 0; init(&out x); x }
