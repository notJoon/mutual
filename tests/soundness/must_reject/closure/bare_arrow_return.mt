linear struct IrqOff { saved: usize }
fn irq_save() -> IrqOff = IrqOff(saved: 0)
fn irq_restore(t: IrqOff) { IrqOff(saved) = t }
fn restore_later(tok: IrqOff) -> once () -> () = () -> irq_restore(tok)
fn main() -> u32 {
    k = restore_later(irq_save())
    0
}
