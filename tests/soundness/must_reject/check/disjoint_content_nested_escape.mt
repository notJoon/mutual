view struct Inner { r: &mut u32 }
view struct Outer { i: &mut Inner }

extern fn next_inner(o: &mut Outer) -> Option<&mut Inner> from disjoint *o

fn bad(o: &mut Outer) {
    mut z: u32 = 1
    a = unsafe { next_inner(&mut *o) }
    match a {
        Some(p) -> { p.r := &mut z }
        None -> {}
    }
}

fn main() -> u32 { 0 }
