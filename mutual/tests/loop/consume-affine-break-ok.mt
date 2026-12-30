// Breaking a consuming loop over affine elements drops the rest.

fn main() {
    for b in [box(1u8), box(2u8)] {
        print(unbox(b))
        break
    }
}
