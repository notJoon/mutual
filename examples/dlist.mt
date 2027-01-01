// Doubly linked list over a fixed array: links are indices, free slots chain through next.

copy struct Node { val: i32, prev: Option<usize>, next: Option<usize> }

struct List { nodes: [Node; 4], head: Option<usize>, tail: Option<usize>, free: Option<usize> }

fn empty() -> List {
  List {
    nodes: [
      Node { val: 0, prev: None, next: Some(1) },
      Node { val: 0, prev: None, next: Some(2) },
      Node { val: 0, prev: None, next: Some(3) },
      Node { val: 0, prev: None, next: None }
    ],
    head: None,
    tail: None,
    free: Some(0)
  }
}

impl List {
  // Returns the slot index, or panics if the list is full.
  fn alloc(&mut self, v: i32) -> usize {
    match self.free {
      None -> panic()
      Some(i) -> {
        self.free := self.nodes[i].next
        self.nodes[i] := Node { val: v, prev: None, next: None }
        i
      }
    }
  }

  fn push_back(&mut self, v: i32) {
    i = self.alloc(v)
    match self.tail {
      None -> self.head := Some(i)
      Some(t) -> {
        self.nodes[t].next := Some(i)
        self.nodes[i].prev := Some(t)
      }
    }
    self.tail := Some(i)
  }

  fn push_front(&mut self, v: i32) {
    i = self.alloc(v)
    match self.head {
      None -> self.tail := Some(i)
      Some(h) -> {
        self.nodes[h].prev := Some(i)
        self.nodes[i].next := Some(h)
      }
    }
    self.head := Some(i)
  }

  // Unlinks slot i in O(1) and returns its value.
  fn remove(&mut self, i: usize) -> i32 {
    n = self.nodes[i]
    match n.prev {
      None -> self.head := n.next
      Some(p) -> self.nodes[p].next := n.next
    }
    match n.next {
      None -> self.tail := n.prev
      Some(q) -> self.nodes[q].prev := n.prev
    }
    self.nodes[i].next := self.free
    self.free := Some(i)
    n.val
  }

  fn print_forward(&self) {
    mut cur = self.head
    while let Some(i) = cur {
      print(self.nodes[i].val)
      cur := self.nodes[i].next
    }
  }

  fn print_backward(&self) {
    mut cur = self.tail
    while let Some(i) = cur {
      print(self.nodes[i].val)
      cur := self.nodes[i].prev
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
