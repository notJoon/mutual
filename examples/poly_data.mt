struct W { f: forall a. a -> a }

enum E { P(forall a. a -> a) }

fn main() -> bool {
    // 필드와 payload에 담긴 다형 함수를 두 타입에서 호출한다.
    w = W { f: x -> x }
    print((w.f)(1u8))
    match P(x -> x) {
        P(g) -> {
            print(g(2u8))
            (w.f)(g(true))
        }
    }
}
