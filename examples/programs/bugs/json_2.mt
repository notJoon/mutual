-- expected: run: 3. actual: check passes, run/oracle report
-- `unsupported_feature: binary is not implemented for this execution target`.
-- Same for != < >= on char; `match c { 'a' -> .. }` is "pattern is not implemented".
fn main() -> u32 {
    c = 'a'
    if c == 'a' { 3 } else { 0 }
}
