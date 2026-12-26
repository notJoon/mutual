extern fn get() -> Result<u32, u32>
extern fn wrap(v: u32) -> Result<u32, u32>
fn f() -> Result<u32, u32> {
    r = unsafe { get() }
    v = r?
    unsafe { wrap(v) }
}
fn main() -> u32 { 0 }
