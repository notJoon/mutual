linear struct IrqOff { saved: usize }
fn irq_save() -> IrqOff = IrqOff(saved: 0)
fn irq_restore(t: IrqOff) { IrqOff(saved) = t }
fn drop_it<g: (once () -> ()) + ?Discard>(f: g) {}
fn main() -> u32 {
    tok = irq_save()
    drop_it(() -> irq_restore(tok))
    0
}
