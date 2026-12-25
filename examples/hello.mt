pub add_pure(a: u64, b: u64) -> u64 = a +% b

pub longest(a: &str, b: &str) -> &str {
    if a.len() >= b.len() { a } else { b }
}

linear type IrqOff(saved: usize)

irq_save() -> IrqOff {
    IrqOff(saved: 0)
}

irq_restore(t: IrqOff) {
    IrqOff(saved: saved) = t
}

pub main() -> u64 {
    tok = irq_save()
    res = add_pure(19, 23)
    irq_restore(tok)
    res
}
