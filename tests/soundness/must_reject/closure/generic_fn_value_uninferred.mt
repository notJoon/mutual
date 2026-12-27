-- a generic function used as a value needs its type arguments fixed by its use
fn id<a>(x: a) -> a = x
fn main() -> u32 { f = id; 0 }
