-- returns 1
late static mut SLOT: u32
fill(dst: &out u32, flag: bool) {
    if flag { *dst := 1; return }
    *dst := 0
}
main() -> u32 {
    fill(&out SLOT, true)
    SLOT
}
