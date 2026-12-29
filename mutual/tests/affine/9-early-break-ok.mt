// An unreachable move after break has no effect outside the loop.
fn main() {
    x = box(1u8)
    loop {
        break
        x;
    }
    print(unbox(x))
}
