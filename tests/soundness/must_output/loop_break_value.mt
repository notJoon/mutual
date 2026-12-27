enum R { Found(u32), Missing }
fn find(xs: &[u32], k: u32) -> R {
    mut i: usize = 0
    loop {
        if i == xs.len() { break Missing }
        if xs[i] == k { break Found(i_u32(i)) }
        i := i + 1
    }
}
fn i_u32(i: usize) -> u32 { mut n: u32 = 0; mut j: usize = 0; while j < i { n := n + 1; j := j + 1 }; n }
fn main() -> u32 {
    a: [u32; 4] = [5, 6, 7, 8]
    x = match find(&a, 7) { Found(i) -> i; Missing -> 99 }
    y = match find(&a, 1) { Found(i) -> i; Missing -> 99 }
    x * 100 + y
}
