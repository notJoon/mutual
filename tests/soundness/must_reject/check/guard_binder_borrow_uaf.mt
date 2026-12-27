enum E { A(Box<u32>), B }

fn bad(e: E) -> u32 {
    z: u32 = 0
    mut r: &u32 = &z
    match e {
        A(b) if { r := &*b; true } -> {
            _ = unbox(b)
            *r
        }
        _ -> 0
    }
}

fn main() -> u32 = bad(A(box(42)))
