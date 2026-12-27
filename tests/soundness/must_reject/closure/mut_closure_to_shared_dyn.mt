-- rule 34: a closure that writes a capture is `mut`; it does not fit a shared `dyn`
fn call(f: &dyn (() -> ())) { f() }
fn main() -> u32 { mut n: u32 = 0; mut c = () -> { n += 1 }; call(&c); n }
