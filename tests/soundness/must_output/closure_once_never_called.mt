-- expect: 3
-- the env owns a Box that is dropped (freed) at scope end without a call: check with `leaks`
fn main() -> u32 { b = box(7); k = () -> unbox(b); 3 }
