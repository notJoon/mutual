// A nested exclusive call in an argument ends before the outer receiver is borrowed.
struct L { pos: i32, buf: [i32; 2] }

impl L {
    fn bump(&mut self) -> i32 {
        self.pos := self.pos + 1
        self.pos
    }

    fn set_pos(&mut self, p: i32) { self.pos := p * 10 }
}

fn main() {
    mut lx = L { pos: 0, buf: [7, 8] }
    lx.set_pos(lx.bump())
    lx.set_pos({
        lx.buf[0] := 9
        lx.pos
    })
    print(lx)
}
