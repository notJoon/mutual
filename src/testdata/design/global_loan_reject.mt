-- rejects global_interference
-- mutual 언어 설계 v0.1 · 안전한 `static mut`
static mut TICKS: u32 = 0
tick() { TICKS += 1 }

main() -> u32 {
    t = &TICKS
    tick()
    *t
}
