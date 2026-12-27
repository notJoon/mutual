fn eq<t: Eq>(a: t, b: t) -> bool = a == b
fn main() -> bool = eq((), ()) and not (() != ())
