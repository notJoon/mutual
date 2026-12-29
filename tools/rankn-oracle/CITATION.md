# rankn-oracle 출처

mutual 타입 검사기의 테스트(`mutual/tests/rankn_oracle.rs`)를 위해 가져옴.

> Simon Peyton Jones, Dimitrios Vytiniotis, Stephanie Weirich, Mark Shields.
> *Practical type inference for arbitrary-rank types.*
> Journal of Functional Programming 17(1), 2007, pp. 1–82.
> https://www.microsoft.com/en-us/research/publication/practical-type-inference-for-arbitrary-rank-types/

- 출처: https://github.com/namin/higher-rank (커밋: `6e448333f60441f645cc18aaae79348f03904317`)

## 고친 것

GHC 9 이후 `fail`이 `Monad`에서 `MonadFail`로 옮겨진 데 맞춰 `TcMonad.lhs`만 수정함. 그 외 변경은 없음.

```diff
 instance Monad Tc where
    return x = Tc (\_env -> return (Right x))
-   fail err = Tc (\_env -> return (Left (text err)))
    m >>= k  = ...
+
+instance MonadFail Tc where
+   fail err = Tc (\_env -> return (Left (text err)))
```

## 한계

`BasicTypes.lhs`의 `Eq Type`은 중첩된 `forall`을 비교하지 못함. 테스트 편의를 위해 건너뛴 것으로 처리함.
