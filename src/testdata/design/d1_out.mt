-- returns 1
fn fill(dst: &out u32, flag: bool) {
    if flag { *dst := 1; return }
    *dst := 0
}
fn main() -> u32 {
    mut slot: u32 = 0
    fill(&out slot, true)
    slot
}
