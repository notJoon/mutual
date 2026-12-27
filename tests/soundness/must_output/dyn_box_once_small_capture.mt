struct One { a: u8 }
struct Four { a: u32 }
struct Twelve { a: u32, b: u32, c: u32 }

fn main() -> u32 {
    s1 = One(a: 7)
    f1: Box<dyn ((once () -> u32) + Escape)> = box(() -> {
        One(a) = s1
        widen(a)
    })
    s4 = Four(a: 10)
    f4: Box<dyn ((once () -> u32) + Escape)> = box(() -> {
        Four(a) = s4
        a
    })
    s12 = Twelve(a: 5, b: 9, c: 11)
    f12: Box<dyn ((once () -> u32) + Escape)> = box(() -> {
        Twelve(a, b, c) = s12
        a + b + c
    })
    f1() + f4() + f12()
}
