# mutual_types

`mutual` v0.1.0의 타입 대수, 소유권·뷰 속성, 함수 요약 모델을 정의하는 순수 도메인 패키지입니다.

## 역할 및 동작
- **Rank-1 타입 시스템**: `MonoType`(τ)과 제네릭 파라미터(`GenericParamDef`), 호출 가능 바운드(`CallableBound`)를 정의합니다.
- **구조적 속성 유도**: `TypeArena.propsOf`로 `Copy`, `Discard`, `Escape`, `Send`, `Share`와 사용 등급(`copy` / `affine` / `linear`)을 자동 유도합니다.
- **표준 정수 폭·레이아웃**: 표준 정수 폭(`u8`/`u16`/`u32`/`u64`/`usize`, `i8`/`i16`/`i32`/`i64`/`isize`)과 `default`/`extern` 구조체 레이아웃, `IrqLock`/`Mutex`/`Atomic` 등 내장 타입을 표현합니다.
- **함수 요약**: 성분별 반환 출처(`RetOrigin`, `disjoint` 포함), `flow`, `init`으로 구성된 `FnSummary`와 선언된 `from` 상한(`DeclaredBounds`)을 정의합니다.
