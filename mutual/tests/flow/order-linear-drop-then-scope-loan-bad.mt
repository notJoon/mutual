// At the block end the owner drop of the unconsumed linear `t` is reported before the escaping view of it.
linear struct Tx { id: u32 }

fn main() {
  r = {
    t = Tx { id: 1 }
    &t.id
  }
  print(*r)
}
