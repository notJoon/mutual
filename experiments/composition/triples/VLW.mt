-- pair: VLW
-- expect: 15
linear struct Res { v: u32, step: u32 }
fn step_of(r: &Res) -> &u32 from r.step = &r.step
fn close(r: Res) -> u32 {
    Res(v: v, step: _) = r
    v
}
fn main() -> u32 {
    mut r = Res(v: 0, step: 3)
    mut i: u32 = 0
    while i < 5 {
        s = step_of(&r)
        k = *s
        Res(v: v, step: st) = r
        r := Res(v: v + k, step: st)
        i := i + 1
    }
    close(r)
}
