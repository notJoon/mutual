// Doubly linked list in an arena with branded, generation-checked handles.
// The brand `b` is bound by `with_list`, so a handle cannot outlive its list or reach another list.
// A removed slot bumps its generation, so an old handle to it is detected instead of aliasing.
copy enum Link { Nil, At(usize) }

copy struct Id<b> { i: usize, gen: u32 }

copy struct Slot { val: i32, gen: u32, live: bool, prev: Link, next: Link }

struct List<b> { slots: [Slot; 4], head: Link, tail: Link, free: Link }

fn with_list<r>(k: forall b. List<b> -> r) -> r {
  k(List {
    slots: [
      Slot { val: 0, gen: 0, live: false, prev: Nil, next: At(1) },
      Slot { val: 0, gen: 0, live: false, prev: Nil, next: At(2) },
      Slot { val: 0, gen: 0, live: false, prev: Nil, next: At(3) },
      Slot { val: 0, gen: 0, live: false, prev: Nil, next: Nil }
    ],
    head: Nil,
    tail: Nil,
    free: At(0)
  })
}

impl List<b> {
  fn contains(&self, id: Id<b>) -> bool {
    self.slots[id.i].live && self.slots[id.i].gen == id.gen
  }

  // Panics on a handle whose node was removed.
  fn get(&self, id: Id<b>) -> i32 {
    if !self.contains(id) { panic() }
    self.slots[id.i].val
  }

  fn alloc(&mut self, v: i32) -> usize {
    match self.free {
      Nil -> panic()
      At(i) -> {
        self.free := self.slots[i].next
        self.slots[i].val := v
        self.slots[i].live := true
        self.slots[i].prev := Nil
        self.slots[i].next := Nil
        i
      }
    }
  }

  fn push_back(&mut self, v: i32) -> Id<b> {
    i = self.alloc(v)
    match self.tail {
      Nil -> self.head := At(i)
      At(t) -> {
        self.slots[t].next := At(i)
        self.slots[i].prev := At(t)
      }
    }
    self.tail := At(i)
    Id { i: i, gen: self.slots[i].gen }
  }

  fn push_front(&mut self, v: i32) -> Id<b> {
    i = self.alloc(v)
    match self.head {
      Nil -> self.tail := At(i)
      At(h) -> {
        self.slots[h].prev := At(i)
        self.slots[i].next := At(h)
      }
    }
    self.head := At(i)
    Id { i: i, gen: self.slots[i].gen }
  }

  // Unlinks the node in O(1) and returns its value.
  fn remove(&mut self, id: Id<b>) -> i32 {
    v = self.get(id)
    s = self.slots[id.i]
    match s.prev {
      Nil -> self.head := s.next
      At(p) -> self.slots[p].next := s.next
    }
    match s.next {
      Nil -> self.tail := s.prev
      At(q) -> self.slots[q].prev := s.prev
    }
    self.slots[id.i].live := false
    self.slots[id.i].gen := s.gen + 1
    self.slots[id.i].next := self.free
    self.free := At(id.i)
    v
  }

  fn print_forward(&self) {
    mut cur = self.head
    while let At(i) = cur {
      print(self.slots[i].val)
      cur := self.slots[i].next
    }
  }

  fn print_backward(&self) {
    mut cur = self.tail
    while let At(i) = cur {
      print(self.slots[i].val)
      cur := self.slots[i].prev
    }
  }
}

fn main() {
  total = with_list(l -> {
    mut l = l
    two = l.push_back(2)
    three = l.push_back(3)
    one = l.push_front(1)
    l.print_forward()
    print(l.remove(two))
    print(l.contains(two))
    four = l.push_back(4)
    print(l.contains(two))
    l.print_backward()
    l.get(one) + l.get(three) + l.get(four)
  })
  print(total)
}
