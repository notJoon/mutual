-- rejects out_param_uninit
-- mutual 언어 설계 v0.1.0 · 전달 방식 (&out)
fn init(p: &out u32) {
    -- output left uninitialized
}

fn main() -> u32 {
    mut slot: u32 = 0
    init(&out slot)
    slot
}
