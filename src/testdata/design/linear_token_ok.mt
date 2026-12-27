-- returns 1
-- mutual 언어 설계 v0.1 · 선형 토큰
linear struct IrqOff { saved: usize }
fn irq_save() -> IrqOff = IrqOff(saved: 0)

fn irq_restore(t: IrqOff) {
    IrqOff(saved: _) = t
}

fn bump(counter: &mut u32) -> u32 {
    t = irq_save()
    *counter += 1
    irq_restore(t)
    *counter
}

fn main() -> u32 {
    mut counter: u32 = 0
    bump(&mut counter)
}
