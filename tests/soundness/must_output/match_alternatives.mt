type Op = Add | Sub | Mul | Push(u32) | Halt
fn is_bin(o: &Op) -> u32 { match *o { Add | Sub | Mul -> 1; _ -> 0 } }
fn cls(n: u32) -> u32 { match n { 0 | 1 -> 10; 2 | 3 | 4 -> 20; _ -> 30 } }
fn main() -> u32 {
    ops: [Op; 5] = [Add, Push(3), Mul, Halt, Sub]
    mut i: usize = 0
    mut c: u32 = 0
    while i < 5 { c := c + is_bin(&ops[i]); i := i + 1 }
    c * 1000 + cls(1) + cls(4) + cls(9)
}
