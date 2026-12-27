fn f(o: &out Box<u32>) { **o := 1 }
fn main() -> u32 { mut x: Box<u32>; f(&out x); unbox(x) }
