fn stash(f: mut u32 -> u32) -> Box<mut u32 -> u32> = box(f)
fn bad() -> Box<mut u32 -> u32> {
    mut n: u32 = 0
    stash(x -> { n += x; n })
}
fn main() -> u32 { 0 }
