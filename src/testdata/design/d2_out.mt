-- rejects out_param_uninit
fn fill(dst: &out u32, flag: bool) {
    if flag { *dst := 1; return }
}
fn main() -> u32 {
    mut slot: u32 = 0
    fill(&out slot, true)
    slot
}
