fn main() -> u32 {
    mut m = None
    mut c = (p) -> { m := Some(p) }
    z = {
        y: u32 = 2
        c(&y)
        0
    }
    match m { Some(r) -> *r; None -> z }
}
