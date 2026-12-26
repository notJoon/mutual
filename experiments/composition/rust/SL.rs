struct Res {
    id: u32,
    size: u32,
}
fn open(id: u32) -> Res {
    Res { id, size: 2 }
}
fn grow(r: Res) -> Res {
    let Res { id: i, size: s } = r;
    Res {
        id: i,
        size: s * 10,
    }
}
fn close(r: Res) -> u32 {
    let Res { id: i, size: s } = r;
    i + s
}
fn run() -> u32 {
    let r = open(22);
    let r = grow(r);
    close(r)
}

fn main() {
    println!("{}", run());
}
