fn id<a>(x: a) -> a { x }

fn make() -> forall a. a -> a {
    x -> x
}

fn pick(fast: bool) -> u8 {
    // 반환된 다형 함수는 바인딩과 분기를 거쳐도 다형으로 남는다.
    f = if fast { id } else { make() }
    if f(fast) { f(1u8) } else { f(2u8) }
}

fn main() {
    print(pick(true))
    print(pick(false))
}
