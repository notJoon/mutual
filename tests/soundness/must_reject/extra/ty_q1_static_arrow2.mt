fn stash(f: u32 -> u32) -> Box<u32 -> u32> = box(f)
fn bad(v: &Vec<u32>) -> Box<u32 -> u32> {
    stash((x: u32) -> { q = v; x })
}
fn main() -> u32 { 0 }
