// The method writes the field being iterated.
struct Stats { bytes: u32, pkts: u32 }
struct Nic { rx: [u32; 2], stats: Stats }

impl Nic {
  fn count(&mut self, p: &u32) {
    self.stats.bytes := self.stats.bytes + *p
    self.stats.pkts := self.stats.pkts + 1
    self.rx[0] := 0
  }

  fn poll(&mut self) {
    for p in &self.rx { self.count(p) }
  }
}

fn main() {
  mut nic = Nic { rx: [5, 7], stats: Stats { bytes: 0, pkts: 0 } }
  nic.poll()
  print(nic.stats)
}
