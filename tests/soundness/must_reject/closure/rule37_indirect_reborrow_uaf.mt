fn run<f: ?Escape + (mut &u32 -> ())>(mut g: f) {
    local: u32 = 42
    g(&local)
}

fn main() -> u32 {
    x: u32 = 1
    mut slot: &u32 = &x
    mut r: &mut &u32 = &mut slot
    run(p -> {
        q = &mut r
        *q := p
    })
    *slot
}
