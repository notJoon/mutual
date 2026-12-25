-- rejects borrow_conflict
-- mutual 언어 설계 v0.1 · 뷰와 빌림
write(p: &u32) -> u32 {
    *p := 42
    *p
}

main() -> u32 {
    mut n: u32 = 0
    write(&n)
}
