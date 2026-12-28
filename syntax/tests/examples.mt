// example 1
fn title(d: &Document) -> &String { &d.header.title }

fn run(d: &mut Document) {
  t = title(d)        // 요약: ret = {d.header.title}
  d.body.normalize()
  print(t)
}

// example 2
impl Lexer {
  fn peek(&self) -> &[u8] { &self.buf[self.pos..] }  // ret {self.buf}, use {buf: R, pos: R}
  fn bump(&mut self) { self.pos := self.pos + 1 }     // use {pos: W}
}

fn next(lx: &mut Lexer) {
  w = lx.peek()
  lx.bump()           // w가 가리키는 lx.buf와 bump가 쓰는 lx.pos는 겹치지 않는다
  eat(w)
}

// example 3
impl Nic {
  fn count(&mut self, p: &Packet) {      // use {stats: W}
    self.stats.bytes := self.stats.bytes + widen(p.len)
    self.stats.pkts := self.stats.pkts + 1
  }
  fn poll(&mut self) {
    for p in &self.rx { self.count(p) }  // rx 공유 대출과 stats 쓰기가 분리된다
  }
}

// example 4
linear struct Tx { id: u32 }
fn commit(t: Tx) -> Result<(), Tx>
fn rollback(t: Tx)

fn update(flag: bool) {
  t = begin()
  if flag {
    match commit(t) { Ok(()) -> (), Err(t) -> rollback(t) }
  }
}   // 거부: flag가 거짓인 경로에서 t를 소비하지 않았다

// example 5
linear view struct Transfer { buf: &mut [u8] }
fn start(buf: &mut [u8]) -> Transfer from buf
fn wait(t: Transfer)

fn read_block() -> u8 {
  mut buf = [0u8; 512]
  t = start(&mut buf)
  // buf[0] := 1       거부: t가 buf를 배타적으로 빌리고 있다
  wait(t)              // 빠뜨리면 거부: 선형 값을 소비하지 않았다
  buf[0]
}

// example 6
fn step(c: &mut Conn) {
  *c := match *c {         // *c를 잠시 비웠다 다시 채운다. panic은 중단이다
    Idle(b) -> Busy(b, 0)
    Busy(b, _) -> Idle(b)
  }
}

// example 7
fn fill(dst: &out u32, flag: bool) {
  if flag { *dst := 1; return }
  *dst := 0
}

// example 8
fn write_all(u: &mut Uart, s: &[u8]) {
  for b in s { u.write_byte(*b) }
}

fn insert<a: Ord>(t: Box<Tree<a>>, x: a) -> Box<Tree<a>> {
  match unbox(t) {
    Leaf -> box(Node(box(Leaf), x, box(Leaf)))
    Node(l, v, r) if x < v -> box(Node(insert(l, x), v, r))
    Node(l, v, r) -> box(Node(l, v, insert(r, x)))
  }
}

// example 9
fn bump(m: &Mutex<Counter>) -> Result<u32, Error> {
  with(m, c -> {        // 임계 구역은 람다다. 손을 바꿔 잡는 잠금(hand-over-hand)은 쓸 수 없다
    c.n := c.n + 1
    check(c.n)?
    Ok(c.n)
  })
}
// 선형 가드로 쓰면 hand-over-hand는 되지만, 가드를 쥔 채로는 `?`를 쓸 수 없다

// example 10
view struct Ctx { src: &str, types: &mut TypeTable }  // 필드 출처가 하나로 합쳐진다
// Vec<&Node>는 쓸 수 없다. 힙 컨테이너에는 뷰를 담지 못한다. 인덱스로 바꾼다

