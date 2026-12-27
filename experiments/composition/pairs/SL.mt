-- pair: SL
-- expect: 42
linear struct Res { id: u32, size: u32 }
fn open(id: u32) -> Res = Res(id: id, size: 2)
fn grow(r: Res) -> Res {
    Res(id: i, size: s) = r
    Res(id: i, size: s * 10)
}
fn close(r: Res) -> u32 {
    Res(id: i, size: s) = r
    i + s
}
fn main() -> u32 {
    r = open(22)
    r = grow(r)
    close(r)
}
