// Doubly linked list over a fixed array: links are indices, free slots chain through next.
copy enum Link { Nil, At(usize) }

copy struct Node { val: i32, prev: Link, next: Link }

struct List { nodes: [Node; 4], head: Link, tail: Link, free: Link }

fn empty() -> List {
  List {
    nodes: [
      Node { val: 0, prev: Nil, next: At(1) },
      Node { val: 0, prev: Nil, next: At(2) },
      Node { val: 0, prev: Nil, next: At(3) },
      Node { val: 0, prev: Nil, next: Nil }
    ],
    head: Nil,
    tail: Nil,
    free: At(0)
  }
}

impl List {
  // A full list returns Nil, so push ignores the value.
  fn alloc(&mut self, v: i32) -> Link {
    match self.free {
      Nil -> Nil
      At(i) -> {
        self.free := self.nodes[i].next
        self.nodes[i] := Node { val: v, prev: Nil, next: Nil }
        At(i)
      }
    }
  }

  fn push_back(&mut self, v: i32) {
    match self.alloc(v) {
      Nil -> ()
      At(i) -> {
        match self.tail {
          Nil -> { self.head := At(i) }
          At(t) -> {
            self.nodes[t].next := At(i)
            self.nodes[i].prev := At(t)
          }
        }
        self.tail := At(i)
      }
    }
  }

  fn push_front(&mut self, v: i32) {
    match self.alloc(v) {
      Nil -> ()
      At(i) -> {
        match self.head {
          Nil -> { self.tail := At(i) }
          At(h) -> {
            self.nodes[h].prev := At(i)
            self.nodes[i].next := At(h)
          }
        }
        self.head := At(i)
      }
    }
  }

  // Unlinks slot i in O(1) and returns its value.
  fn remove(&mut self, i: usize) -> i32 {
    n = self.nodes[i]
    match n.prev {
      Nil -> { self.head := n.next }
      At(p) -> { self.nodes[p].next := n.next }
    }
    match n.next {
      Nil -> { self.tail := n.prev }
      At(q) -> { self.nodes[q].prev := n.prev }
    }
    self.nodes[i].next := self.free
    self.free := At(i)
    n.val
  }

  fn print_forward(&self) {
    mut cur = self.head
    loop {
      match cur {
        Nil -> { break }
        At(i) -> {
          print(self.nodes[i].val)
          cur := self.nodes[i].next
        }
      }
    }
  }

  fn print_backward(&self) {
    mut cur = self.tail
    loop {
      match cur {
        Nil -> { break }
        At(i) -> {
          print(self.nodes[i].val)
          cur := self.nodes[i].prev
        }
      }
    }
  }
}

fn main() {
  mut l = empty()
  l.push_back(2)
  l.push_back(3)
  l.push_front(1)
  l.print_forward()
  l.print_backward()
  print(l.remove(1))
  l.push_back(4)
  l.print_forward()
}
