-- expect: 10
-- the env holds two Boxes; the body moves `a` out and leaves `b`, which drops with the env param (check with `leaks`)
fn main() -> u32 {
    a = box(10)
    b = box(20)
    f = () -> { _ = b; unbox(a) }
    f()
}
