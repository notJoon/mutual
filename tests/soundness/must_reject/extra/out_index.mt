fn fill(o: &out Box<u32>) { *o := box(3) }
fn main() -> u32 {
    mut a: [Box<u32>; 2] = [box(1), box(2)]
    fill(&out a[0])
    unbox(a[0])
}
