-- `z` is written before the loop that first borrows it. Origins are not point-sensitive, so the
-- loan `&z` made inside the loop is treated as live at `z`'s own initialisation. Rust accepts this.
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
