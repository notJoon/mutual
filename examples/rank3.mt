fn both(f: forall a. a -> a) -> bool {
    print(f(1u8))
    f(true)
}

// 다형 함수를 받는 함수를 다시 인자로 받는다.
fn run(k: (forall a. a -> a) -> bool) -> bool {
    k(x -> x)
}

fn main() -> bool {
    run(both)
}
