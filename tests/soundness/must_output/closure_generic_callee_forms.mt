-- expect: 67 (15 + 18 + 7 + 9 + 18)
-- a bounded type parameter instantiated with closures, called through `&f`, `Box<f>` and by value as `once`
fn gen_ref<f: (u32 -> u32)>(g: &f, x: u32) -> u32 = g(x)
fn gen_box<f: (u32 -> u32) + Escape>(g: Box<f>, x: u32) -> u32 = g(x)
fn gen_once<f: (once () -> u32)>(g: f) -> u32 = g()
fn main() -> u32 {
    k: u32 = 3
    c = (x: u32) -> x * k
    b = box(7)
    gen_ref(&c, 5) + gen_box(box(move (x: u32) -> x * k), 6) + gen_once(() -> unbox(b)) + gen_once(() -> k + 6) + gen_ref(&c, 6)
}
