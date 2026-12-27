-- expect: 207 (15 + 101 + 1 + 14 + 21 + 36 + 16 + 3)
-- `Box<dyn>` and fn pointers inside a struct, an enum payload, an array and a tuple (check with `leaks`)
struct H { f: Box<dyn ((u32 -> u32) + Escape)>, g: fn (u32 -> u32), n: u32 }
enum Op { Apply(Box<dyn ((u32 -> u32) + Escape)>), Skip }
fn mk(k: u32) -> Box<dyn ((u32 -> u32) + Escape)> = box(move (x: u32) -> x * k)
fn run(o: Op, x: u32) -> u32 = match o { Apply(f) -> f(x); Skip -> x }
fn main() -> u32 {
    b = box(5)
    h = H(f: box(move (x: u32) -> x + *b), g: x -> x + 100, n: 1)
    f2: fn (u32 -> u32) = x -> x * 2; f3: fn (u32 -> u32) = x -> x * 3; fs: [fn (u32 -> u32); 2] = [f2, f3]
    t: (Box<dyn ((u32 -> u32) + Escape)>, u32) = (mk(4), 9)
    (tf, tn) = t;
    hf = h.f; hg = h.g; hf(10) + hg(1) + h.n + fs[0](7) + fs[1](7) + tf(tn) + run(Apply(mk(2)), 8) + run(Skip, 3)
}
