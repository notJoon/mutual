fn read(r: &u8) -> u8 { *r }

fn main() {
    mut x = 1u8
    t = (&mut x, 1u8)
    ans = match t {
        (r, _) if read(r) == *r -> *r
        _ -> 0u8
    }
    print(ans)
}
