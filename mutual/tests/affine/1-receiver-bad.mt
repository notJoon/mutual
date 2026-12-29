// A method that takes its receiver by value moves an affine receiver.
struct P {
    n: u8
}

impl P {
    fn get(self) -> u8 {
        self.n
    }
}

fn main() {
    p = P {
        n: 9
    }
    print((p.get(), p.get()))
}
