struct W<a> { v: a }
trait Get { fn get(&self) -> u32 }
instance<a> Get for W<a> { fn get(&self) -> u32 = 7 }
fn main() -> u32 {
    w = W::<bool>(v: true)
    w.get()
}
