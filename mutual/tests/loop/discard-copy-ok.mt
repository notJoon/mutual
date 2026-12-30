// `for _ in` over Copy elements is fine.

fn main() {
    for _ in [1u8, 2] {
        print(0u8)
    }
}
