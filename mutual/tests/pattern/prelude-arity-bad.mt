// A pattern names the prelude `Some` with the wrong number of fields.
fn main() {
    print(match Some(1u8) {
        Some -> 1u8
        None -> 0u8
    })
}
