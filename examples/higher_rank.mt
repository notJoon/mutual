fn apply(f: for<a> a -> a) -> bool {
    print(f(7u8))
    f(true)
}

fn main() -> bool {
    // 같은 함수를 두 타입에서 호출한다.
    same = (x -> x : for<a> a -> a)
    apply(same)
}
