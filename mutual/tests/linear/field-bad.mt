// An isolated field move is forbidden even on a path that never returns.
linear struct Transfer { buf: Box<u8> }

fn take(t: Transfer) {
    b = t.buf
    loop {}
}

fn main() {}
