fn main() -> usize {
    a: [u32; 3] = [1, 2, 3]
    b = box(box(box(box(box(box(box(box(box(a)))))))))
    b.len()
}
