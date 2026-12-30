// A view of an indexed element protects every element of the array.
struct L { buf: [u32; 3], pos: u32 }

fn elem(l: &L, i: usize) -> &u32 {
    &l.buf[i]
}

fn main() {
    mut l = L { buf: [7, 8, 9], pos: 0 }
    e = elem(&l, 1)
    l.buf[2] := 5
    print(*e)
}
