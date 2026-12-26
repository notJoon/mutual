-- rejects late_static_uninit
late static mut SLOT: u32
main() -> u32 {
    flag = true
    if flag { SLOT := 1 }
    SLOT
}
