-- bad diagnostic: storing to a whole `&out` scalar is spelled `*o := 7`. Writing `o := 7`
-- gives borrow_conflict "assignment requires a writable place" plus a second
-- type_mismatch, neither suggesting `*o`. expected: one error that says to write `*o`.
fn init(o: &out u32) {
    o := 7
}
fn main() -> u32 { mut x: u32 = 0; init(&out x); x }
