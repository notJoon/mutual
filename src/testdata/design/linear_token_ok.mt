-- returns 1
-- mutual 언어 설계 v0.1 · 선형 토큰
linear type IrqOff(saved: usize)
irq_save() -> IrqOff = IrqOff(saved: 0)

irq_restore(t: IrqOff) {
    IrqOff(saved: _) = t
}

bump(counter: &mut u32) -> u32 {
    t = irq_save()
    *counter += 1
    irq_restore(t)
    *counter
}

main() -> u32 {
    mut counter: u32 = 0
    bump(&mut counter)
}
