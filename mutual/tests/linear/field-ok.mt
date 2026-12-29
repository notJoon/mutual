// A whole record pattern releases the buffer to its binding.
linear struct Transfer { buf: Box<u8> }

fn main() {
    t = Transfer { buf: box(3u8) }
    Transfer { buf } = t
    print(unbox(buf))
}
