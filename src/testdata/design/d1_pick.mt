-- returns 1
late static mut SLOT: u32
pick(flag: bool) -> u32 {
    if flag { SLOT := 1 } else { SLOT := 0 }
    SLOT
}
main() -> u32 { pick(true) }
