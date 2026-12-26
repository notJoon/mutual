-- expected: check error (rule 3: a `&mut` parameter needs `&mut` at the call site,
-- even when the variable already is an exclusive view)
-- actual: check OK, run 2
fn set(p: &mut u32) { *p := 2 }
fn f(p: &mut u32) { set(p) }
fn main() -> u32 {
    mut x: u32 = 0
    f(&mut x)
    x
}
