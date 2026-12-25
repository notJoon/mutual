-- rejects out_param_uninit
-- mutual 언어 설계 v0.1 · 전달 방식
init(p: &out u32) {
    -- output left uninitialized
}

late static mut SLOT: u32

main() -> u32 {
    init(&out SLOT)
    SLOT
}
