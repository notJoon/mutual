fn zero<a>(s: a -> a, z: a) -> a { z }

fn succ(n: forall a. (a -> a, a) -> a) -> forall a. (a -> a, a) -> a {
    (s, z) -> s(n(s, z))
}

fn add(m, n: forall a. (a -> a, a) -> a) -> forall a. (a -> a, a) -> a {
    (s, z) -> m(s, n(s, z))
}

fn main() -> bool {
    // 처치 수 하나를 정수 덧셈과 불리언 반전에 모두 쓴다.
    two = succ(succ(zero))
    five = add(two, succ(add(two, zero)))
    print(five(x -> x + 1, 0u8))
    five(b -> !b, false)
}
