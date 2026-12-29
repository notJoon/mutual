// Calling a local function that shadows print moves its argument.
fn main() {
    x = box(1u8)
    print = y -> {
        unbox(y);
    }
    print(x)
    print(x)
}
