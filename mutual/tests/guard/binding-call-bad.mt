fn bump(r: &mut u8) { *r := *r + 1u8 }

fn main() {
    mut x = 1u8
    t = (&mut x, 1u8)
    ans = match t {
        (r, _) if { bump(r); false } -> 0u8
        (r, _) -> *r
    }
    print(ans)
}
