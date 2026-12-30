// A local cannot escape through a return.
struct P { x: u32 }

fn f() -> &u32 {
    x = 1u32
    &x
}
