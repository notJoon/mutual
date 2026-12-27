-- expect: 6 (two calls adding 3)
fn bump(f: &mut dyn (mut () -> ())) { f(); f() }
fn main() -> u32 {
    mut n: u32 = 0
    mut c = () -> { n += 3 }
    bump(&mut c)
    n
}
