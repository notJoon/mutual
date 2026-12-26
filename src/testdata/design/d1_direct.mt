-- returns 1
late static mut SLOT: u32
main() -> u32 {
    flag = true
    if flag { SLOT := 1 } else { SLOT := 0 }
    SLOT
}
