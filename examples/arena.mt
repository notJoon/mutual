// Doubly linked list in an arena with branded, generation-checked handles.
// The brand `b` is bound by `with_list`, which prevents accidentally mixing handles between lists
// or letting one escape. Fields are not private yet, so `Id { i: h.i, gen: h.gen }` can still forge
// a handle for another list; ruling that out needs field privacy, which awaits modules.
// A removed slot bumps its generation, so an old handle to it is detected instead of aliasing.

copy struct Id<b> { i: usize, gen: u32 }

copy struct Slot { val: i32, gen: u32, live: bool, prev: Option<usize>, next: Option<usize> }

struct List<b> { slots: [Slot; 4], head: Option<usize>, tail: Option<usize>, free: Option<usize> }

fn with_list<r>(k: for<b> List<b> -> r) -> r {
  k(List::new())
}

impl List<b> {
  fn new() -> List<b> {
    mut slots = [Slot { val: 0, gen: 0, live: false, prev: None, next: None }; 4]
    for i in 0..3usize {
      slots[i].next := Some(i + 1)
    }
    List { slots, head: None, tail: None, free: Some(0) }
  }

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
      None -> panic()
      Some(i) -> {
        self.free := self.slots[i].next
        self.slots[i] := Slot { val: v, live: true, prev: None, next: None, ..self.slots[i] }
        i
      }
    }
  }

  fn push_back(&mut self, v: i32) -> Id<b> {
    i = self.alloc(v)
    match self.tail {
      None -> self.head := Some(i)
      Some(t) -> {
        self.slots[t].next := Some(i)
        self.slots[i].prev := Some(t)
      }
    }
    self.tail := Some(i)
    Id { i, gen: self.slots[i].gen }
  }

  fn push_front(&mut self, v: i32) -> Id<b> {
    i = self.alloc(v)
    match self.head {
      None -> self.tail := Some(i)
      Some(h) -> {
        self.slots[h].prev := Some(i)
        self.slots[i].next := Some(h)
      }
    }
    self.head := Some(i)
    Id { i, gen: self.slots[i].gen }
  }

  // Unlinks the node in O(1) and returns its value.
  fn remove(&mut self, id: Id<b>) -> i32 {
    v = self.get(id)
    s = self.slots[id.i]
    match s.prev {
      None -> self.head := s.next
      Some(p) -> self.slots[p].next := s.next
    }
    match s.next {
      None -> self.tail := s.prev
      Some(q) -> self.slots[q].prev := s.prev
    }
    self.slots[id.i].live := false
    self.slots[id.i].gen := s.gen + 1
    self.slots[id.i].next := self.free
    self.free := Some(id.i)
    v
  }

  fn print_forward(&self) {
    mut cur = self.head
    while let Some(i) = cur {
      print(self.slots[i].val)
      cur := self.slots[i].next
    }
  }

  fn print_backward(&self) {
    mut cur = self.tail
    while let Some(i) = cur {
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
