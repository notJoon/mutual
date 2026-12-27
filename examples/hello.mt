pub fn add_pure(a: u64, b: u64) -> u64 = a +% b

pub fn longest(a: &str, b: &str) -> &str from a, b {
    if a.len() >= b.len() { a } else { b }
}

linear struct IrqOff { saved: usize }

fn irq_save() -> IrqOff {
    IrqOff(saved: 0)
}

fn irq_restore(t: IrqOff) {
    IrqOff(saved: saved) = t
}

pub fn main() -> u64 {
    tok = irq_save()
    res = add_pure(19, 23)
    irq_restore(tok)
    res
}
