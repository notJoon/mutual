copy struct S1 { f0: u16, f1: i64 }
fn pick<t: Copy>(c: bool, a: t, b: t) -> t = if c { a } else { b }
fn st_28(acc: (char, S1)) -> (char, S1) {
  h27: (char, S1) = acc;
  h27
}
fn lp_26(n: u32, acc: (char, S1)) -> (char, S1) { if n == 0 { acc } else { become lp_26(n - 1, st_28(acc)) } }
fn main() -> u64 {
  h10: S1 = S1(f0: 1, f1: 0);
  h12: S1 = h10;
  h13: (char, S1) = ('x', h12);
  h15: S1 = S1(f0: 1, f1: 1);
  h16: (char, S1) = ('x', h15);
  h19: (char, S1) = h16;
  h22: (char, S1) = h19;
  mut v9: (char, S1) = pick(true, h13, h22);
  mut v25: [u32; 1] = [59; 1];
  v29: (char, S1) = lp_26(3, v9);
  h31: u32 = v25[0];
  h32: u32 = wrap(h31);
  v30: u32 = h32;
  h33: u64 = 1;
  h34: char = 'z';
  h35: [u32; 1] = [v30];
  h37: [u32; 1] = v25;
  h38: [u32; 1] = pick(((h33 != 2) or (h34 != 'b')), h35, h37);
  ((((((1))))))
}
