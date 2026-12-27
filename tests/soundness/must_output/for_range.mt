fn main() -> i32 {
    mut n: i32 = 0
    mut end: i32 = 6
    for i in -2..end {
        end := 0
        if i == 1 { continue }
        if i == 5 { break }
        n += i
    }
    z: i32 = 2
    for i in z..z { n := 99 }
    n
}
