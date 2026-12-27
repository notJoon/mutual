-- expect: 1069 (20 + 30 + 14 + 1005)
-- `&dyn` and `&mut dyn` passed on and reborrowed; a `Box<dyn>` called through a shared reference
fn inner(f: &dyn (u32 -> u32), x: u32) -> u32 = f(x)
fn outer(f: &dyn (u32 -> u32), x: u32) -> u32 = inner(f, x) + inner(&*f, x + 1)
fn bump2(g: &mut dyn (mut () -> ())) { g() }
fn bump(g: &mut dyn (mut () -> ())) { bump2(&mut g); g() }
fn viabox(b: &Box<dyn ((u32 -> u32) + Escape)>, x: u32) -> u32 = b(x)
fn main() -> u32 {
    k: u32 = 10
    c = (x: u32) -> x * k
    mut n: u32 = 0
    mut m = () -> { n += 7 }
    bump(&mut m)
    bx: Box<dyn ((u32 -> u32) + Escape)> = box((x: u32) -> x + 1000)
    outer(&c, 2) + n + viabox(&bx, 5)
}
