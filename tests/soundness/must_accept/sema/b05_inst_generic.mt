struct W<a> { v: a }
trait Get<t> { fn get(w: &t) -> u32 }
instance<a> Get<W<a>> { fn get(w: &W<a>) -> u32 = 7 }
fn main() -> u32 {
    w = W::<bool>(v: true)
    w.get()
}
