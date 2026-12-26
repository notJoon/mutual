-- rejects dangling_return_view
hold(p: &mut &u32) -> & &u32 { &*p }
pub leak(x: &u32) -> & &u32 { mut v = x; hold(&mut v) }
main() -> u32 { x: u32 = 4; r = leak(&x); **r }
