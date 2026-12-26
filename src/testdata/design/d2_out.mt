-- rejects out_param_uninit
late static mut SLOT: u32
fill(dst: &out u32, flag: bool) {
    if flag { *dst := 1; return }
}
main() -> u32 {
    fill(&out SLOT, true)
    SLOT
}
