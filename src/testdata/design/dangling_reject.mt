-- rejects dangling_return_view
-- mutual 언어 설계 v0.1 · 뷰와 출처
fn ref_to(input: &u32) -> &u32 {
    local: u32 = 1
    &local
}

fn main() -> u32 {
    x: u32 = 23
    result = ref_to(&x)
    *result
}
