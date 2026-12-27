fn main() -> i32 {
    mut n: i32 = 0
    mut end: i32 = 6
    for i in -2..end {
        end := 0
        if i == 1 { continue }
        if i == 5 { break }
        n += i
    }
    for i in 2..2 { n := 99 }
    n
}
