// `for<..>` binds each type variable once.
struct T { f: for<a, a> a -> a }

fn main() {}
