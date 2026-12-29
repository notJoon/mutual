// Moving a nested field prevents reading the tuple that contains it.
fn main() {
    t = ((box(1u8), box(2u8)), box(3u8))
    x = t.0.1
    print(t.0)
}
