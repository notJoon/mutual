-- rejects origin_bound_violation
-- mutual 언어 설계 v0.1 · 출처 슬롯과 `from` 절
fn pick(a: &u32, b: &u32) -> &u32 from a = b

fn main() -> u32 {
    x: u32 = 19
    y: u32 = 23
    ref = pick(&x, &y)
    *ref
}
