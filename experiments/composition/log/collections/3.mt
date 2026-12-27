-- program: collections
-- expect: 1384144352
-- Box-linked binary search tree, array binary min-heap with heap sort, Dijkstra over an
-- adjacency matrix using that heap, and a linear transaction handle over the tree.
-- Expected value computed by scratchpad/programs/collections/model.py, which uses
-- different algorithms (a list-based tree model, sorted(), Floyd-Warshall).

fn mix(h: u32, x: u32) -> u32 = h *% 31 +% x
fn flag(b: bool) -> u32 = if b { 1 } else { 0 }

-- ---- binary search tree ----

-- There are no `&x` pattern binders yet (bugs/collections_1.mt), so every operation moves
-- the node out of `*t`, works on the owned Box, and puts it back.
enum Tree { Nil, Branch(Box<Node>) }
struct Node { key: u32, left: Tree, right: Tree }

fn take(t: &mut Tree) -> Tree {
    c = *t
    *t := Nil
    c
}

fn insert(t: &mut Tree, k: u32) -> bool {
    match *t {
        Nil -> {
            *t := Branch(box(Node(key: k, left: Nil, right: Nil)))
            true
        }
        Branch(mut n) -> {
            added = if k < n.key {
                insert(&mut n.left, k)
            } else if k > n.key {
                insert(&mut n.right, k)
            } else {
                false
            }
            *t := Branch(n)
            added
        }
    }
}

fn contains(t: &mut Tree, k: u32) -> bool {
    match *t {
        Nil -> {
            *t := Nil
            false
        }
        Branch(mut n) -> {
            found = if k < n.key {
                contains(&mut n.left, k)
            } else if k > n.key {
                contains(&mut n.right, k)
            } else {
                true
            }
            *t := Branch(n)
            found
        }
    }
}

fn is_nil(t: &mut Tree) -> bool {
    match *t {
        Nil -> {
            *t := Nil
            true
        }
        Branch(n) -> {
            *t := Branch(n)
            false
        }
    }
}

fn min_key(t: &mut Tree, best: u32) -> u32 {
    match *t {
        Nil -> {
            *t := Nil
            best
        }
        Branch(mut n) -> {
            k = n.key
            r = min_key(&mut n.left, k)
            *t := Branch(n)
            r
        }
    }
}

fn remove(t: &mut Tree, k: u32) -> bool {
    match *t {
        Nil -> {
            *t := Nil
            false
        }
        Branch(mut n) -> {
            if k != n.key {
                gone = if k < n.key { remove(&mut n.left, k) } else { remove(&mut n.right, k) }
                *t := Branch(n)
                return gone
            }
            if is_nil(&mut n.left) {
                c = take(&mut n.right)
                *t := c
            } else if is_nil(&mut n.right) {
                c = take(&mut n.left)
                *t := c
            } else {
                succ = min_key(&mut n.right, 0)
                _ = remove(&mut n.right, succ)
                n.key := succ
                *t := Branch(n)
            }
            true
        }
    }
}

fn height(t: &mut Tree) -> u32 {
    match *t {
        Nil -> {
            *t := Nil
            0
        }
        Branch(mut n) -> {
            a = height(&mut n.left)
            b = height(&mut n.right)
            *t := Branch(n)
            1 + if a > b { a } else { b }
        }
    }
}

fn walk(t: &mut Tree, dst: &mut [u32; 32], count: &mut usize) {
    match *t {
        Nil -> { *t := Nil }
        Branch(mut n) -> {
            walk(&mut n.left, &mut *dst, &mut *count)
            (*dst)[*count] := n.key
            *count := *count + 1
            walk(&mut n.right, &mut *dst, &mut *count)
            *t := Branch(n)
        }
    }
}

fn digest(t: &mut Tree, h: u32) -> u32 {
    mut keys: [u32; 32] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    mut count: usize = 0
    walk(&mut *t, &mut keys, &mut count)
    mut r = mix(h, height(&mut *t))
    mut i: usize = 0
    while i < count {
        r := mix(r, keys[i])
        i := i + 1
    }
    r
}

fn tree_test() -> u32 {
    mut t: Tree = Nil
    mut h: u32 = 1
    keys: [u32; 15] = [50, 30, 70, 20, 40, 60, 80, 35, 45, 65, 30, 75, 85, 10, 50]
    mut i: usize = 0
    while i < keys.len() {
        h := mix(h, flag(insert(&mut t, keys[i])))
        i := i + 1
    }
    h := digest(&mut t, h)
    -- leaf, one child, two children, root, absent
    dels: [u32; 8] = [10, 20, 60, 30, 50, 99, 70, 80]
    i := 0
    while i < dels.len() {
        h := mix(h, flag(remove(&mut t, dels[i])))
        h := mix(h, flag(contains(&mut t, dels[i])))
        h := digest(&mut t, h)
        i := i + 1
    }
    mut k: u32 = 0
    while k <= 90 {
        h := mix(h, flag(contains(&mut t, k)))
        k := k + 5
    }
    -- drain completely, then reuse
    k := 0
    while k <= 90 {
        _ = remove(&mut t, k)
        k := k + 1
    }
    h := mix(h, flag(is_nil(&mut t)))
    k := 0
    while k < 20 {
        _ = insert(&mut t, k * 7 % 20)
        k := k + 1
    }
    digest(&mut t, h)
}

-- ---- binary min-heap ----

copy struct Item { key: u32, node: usize }
struct Heap { items: [Item; 32], len: usize }

fn new_heap() -> Heap {
    e = Item(key: 0, node: 0)
    Heap(items: [e, e, e, e, e, e, e, e, e, e, e, e, e, e, e, e, e, e, e, e, e, e, e, e, e, e, e, e, e, e, e, e], len: 0)
}

fn swap(h: &mut Heap, i: usize, j: usize) {
    a = h.items[i]
    h.items[i] := h.items[j]
    h.items[j] := a
}

fn push(h: &mut Heap, it: Item) {
    mut i = h.len
    h.items[i] := it
    h.len := i + 1
    while i > 0 {
        p = (i - 1) / 2
        if h.items[p].key <= h.items[i].key { break }
        swap(&mut *h, i, p)
        i := p
    }
}

fn pop(h: &mut Heap, top: &out Item) -> bool {
    if h.len == 0 {
        *top := Item(key: 0, node: 0)
        return false
    }
    *top := h.items[0]
    h.len := h.len - 1
    h.items[0] := h.items[h.len]
    mut i: usize = 0
    loop {
        l = 2 * i + 1
        if l >= h.len { break }
        mut m = l
        if l + 1 < h.len and h.items[l + 1].key < h.items[l].key { m := l + 1 }
        if h.items[i].key <= h.items[m].key { break }
        swap(&mut *h, i, m)
        i := m
    }
    true
}

fn heap_sort(xs: &mut [u32]) {
    mut h = new_heap()
    mut i: usize = 0
    while i < xs.len() {
        push(&mut h, Item(key: (*xs)[i], node: i))
        i := i + 1
    }
    mut it = Item(key: 0, node: 0)
    i := 0
    while pop(&mut h, &out it) {
        (*xs)[i] := it.key
        i := i + 1
    }
}

fn fold(xs: &[u32], seed: u32) -> u32 {
    mut r = seed
    mut i: usize = 0
    while i < xs.len() {
        r := mix(r, (*xs)[i])
        i := i + 1
    }
    r
}

fn heap_test() -> u32 {
    mut a: [u32; 12] = [9, 4, 7, 1, 8, 2, 6, 3, 5, 0, 4, 9]
    mut b: [u32; 1] = [42]
    mut c: [u32; 8] = [80, 70, 60, 50, 40, 30, 20, 10]
    heap_sort(&mut a)
    heap_sort(&mut b)
    heap_sort(&mut c)
    mut r = fold(&c, fold(&b, fold(&a, 2)))
    -- interleaved push and pop
    mut h = new_heap()
    mut it = Item(key: 0, node: 0)
    mut i: u32 = 0
    mut n: usize = 0
    while i < 40 {
        push(&mut h, Item(key: i * 37 % 101, node: n))
        if i % 3 == 2 {
            r := mix(r, flag(pop(&mut h, &out it)))
            r := mix(r, it.key)
        }
        i := i + 1
    }
    while pop(&mut h, &out it) { r := mix(r, it.key) }
    mix(r, flag(pop(&mut h, &out it)))
}

-- ---- Dijkstra ----

fn dijkstra(g: &[u32; 64], src: usize, dist: &out [u32; 8]) {
    inf: u32 = 1000000
    *dist := [inf, inf, inf, inf, inf, inf, inf, inf]
    dist[src] := 0
    mut h = new_heap()
    push(&mut h, Item(key: 0, node: src))
    mut it = Item(key: 0, node: 0)
    while pop(&mut h, &out it) {
        u = it.node
        if it.key > dist[u] { continue }
        mut v: usize = 0
        while v < 8 {
            w = (*g)[u * 8 + v]
            if w != 0 and it.key + w < dist[v] {
                dist[v] := it.key + w
                push(&mut h, Item(key: it.key + w, node: v))
            }
            v := v + 1
        }
    }
}

fn graph_test() -> u32 {
    g: [u32; 64] =
    [0, 4, 1, 0, 0, 0, 0, 0,
     4, 0, 2, 1, 0, 0, 0, 0,
     1, 2, 0, 5, 0, 20, 0, 0,
     0, 1, 5, 0, 3, 0, 12, 0,
     0, 0, 0, 3, 0, 2, 0, 0,
     0, 0, 20, 0, 2, 0, 1, 0,
     0, 0, 0, 12, 0, 1, 0, 0,
     0, 0, 0, 0, 0, 0, 0, 0]
    mut dist: [u32; 8] = [0, 0, 0, 0, 0, 0, 0, 0]
    mut r: u32 = 3
    mut s: usize = 0
    while s < 8 {
        dijkstra(&g, s, &out dist)
        r := fold(&dist, r)
        s := s + 1
    }
    r
}

-- ---- transaction over the tree ----

-- Undo log of the keys this transaction actually added.
linear struct Txn { added: [u32; 8], n: usize }

fn begin() -> Txn = Txn(added: [0, 0, 0, 0, 0, 0, 0, 0], n: 0)

fn txn_insert(tx: Txn, t: &mut Tree, k: u32) -> Txn {
    Txn(added: log, n: n) = tx
    mut a = log
    if insert(&mut *t, k) {
        a[n] := k
        Txn(added: a, n: n + 1)
    } else {
        Txn(added: a, n: n)
    }
}

fn commit(tx: Txn) -> usize {
    Txn(added: _, n: n) = tx
    n
}

fn rollback(tx: Txn, t: &mut Tree) {
    Txn(added: a, n: n) = tx
    mut i = n
    while i > 0 {
        i := i - 1
        _ = remove(&mut *t, a[i])
    }
}

fn txn_test() -> u32 {
    mut t: Tree = Nil
    mut r: u32 = 4
    mut round: u32 = 0
    while round < 6 {
        mut tx = begin()
        mut j: u32 = 0
        while j < 5 {
            tx := txn_insert(tx, &mut t, (round * 13 + j * 29) % 47)
            j := j + 1
        }
        if round % 3 == 1 {
            rollback(tx, &mut t)
        } else {
            added = commit(tx)
            r := mix(r, if added == 5 { 5 } else { 100 })
        }
        r := digest(&mut t, r)
        round := round + 1
    }
    r
}

fn main() -> u32 {
    mix(mix(mix(tree_test(), heap_test()), graph_test()), txn_test())
}
