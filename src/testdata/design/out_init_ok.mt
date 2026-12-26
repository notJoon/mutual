-- returns 7
-- mutual 언어 설계 v0.1.0 · 전달 방식 (&out)
fn init(p: &out u32) {
    *p := 7
}

fn main() -> u32 {
    mut slot: u32 = 0
    init(&out slot)
    slot
}
