copy struct S { v: u32 }

fn main() -> u32 {
    z: u32 = 0
    mut r: &u32 = &z
    {
        r := &S(v: 42).v
    }
    *r
}
