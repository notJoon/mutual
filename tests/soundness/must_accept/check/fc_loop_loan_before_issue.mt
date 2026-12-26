-- `z` is written before the loop that first borrows it. The loan `&z` is made inside the loop, so it
-- cannot be live at `z`'s own initialisation, even though origins are not point-sensitive.
fn main() -> u32 {
    x: u32 = 10
    mut best = &x
    z: u32 = 30
    mut i: u32 = 0
    while i < 1 {
        best := &z
        i := i + 1
    }
    *best
}
