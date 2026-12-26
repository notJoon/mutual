-- expected: check OK, run 2 (grammar: pattern ::= pat ("|" pat)*, rule 15)
-- actual: error[unsupported_feature] on the or-pattern (with or without binders)
copy type E = A | B | C
fn main() -> u32 {
    e = B
    match e {
        A | B -> 2
        C -> 3
    }
}
