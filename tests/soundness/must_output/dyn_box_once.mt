-- expect: 9
-- a `once` closure in a Box<dyn> is consumed by its call, and the Box with it
fn run_once(f: Box<dyn ((once () -> u32) + Escape)>) -> u32 = f()
fn main() -> u32 {
    b = box(9)
    run_once(box(() -> unbox(b)))
}
