struct W<a> { v: a }
fn cast<b, c>(w: W<c>) -> b {
    W(v: z) = w
    z
}
fn mk() -> W<bool> = W::<bool>(v: true)
fn main() -> u64 = cast::<u64, bool>(mk())
