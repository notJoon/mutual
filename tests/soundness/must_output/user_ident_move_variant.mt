enum Cmd { Move(i32, i32), Stop }

fn main() -> i32 {
    c = Move(3, 4)
    match c {
        Move(x, y) -> x + y
        Stop -> 0
    }
}
