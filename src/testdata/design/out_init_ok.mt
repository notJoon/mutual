-- returns 7
-- mutual 언어 설계 v0.1 · 전달 방식
init(p: &out u32) {
    *p := 7
}

late static mut SLOT: u32

main() -> u32 {
    init(&out SLOT)
    SLOT
}
