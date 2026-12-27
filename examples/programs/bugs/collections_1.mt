-- missing feature (grammar.md rule 10): `&x` / `&mut x` pattern binders.
-- expected: check OK, run 7. actual: unsupported_feature "binding or matching this
-- pattern is not implemented", plus a cascading unresolved_name for `x`.
-- Without it a non-Copy enum payload (Box, recursive enum) cannot be read through a view.
enum E { A, B(u32) }
fn f(e: &E) -> u32 {
    match *e {
        A -> 0
        B(&x) -> *x
    }
}
fn main() -> u32 { e = B(7); f(&e) }
