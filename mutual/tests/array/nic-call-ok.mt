// The call borrows only the stats it writes, so an element of rx stays borrowed across it.
struct Nic { rx: [u32; 3], stats: u32 }

impl Nic {
    fn count(&mut self, p: &u32) {
        self.stats := self.stats + *p
    }

    fn poll(&mut self) {
        mut i = 0usize
        while i < 3 {
            self.count(&self.rx[i])
            i := i + 1
        }
    }
}

fn main() {
    mut nic = Nic { rx: [2, 3, 4], stats: 0 }
    nic.poll()
    print(nic.stats)
}
