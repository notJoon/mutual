# mutual_types

`mutual`의 타입 대수, 소유권·뷰 속성, 효과, 함수 요약 모델을 정의하는 순수 도메인 패키지입니다.

## 역할 및 동작
- **술어적 계층 타입**: `PolyType`(σ), `RhoType`(ρ), `MonoType`(τ)를 Zig 타입으로 분리해 단일화 변수가 단형 타입으로만 인스턴스화되도록 강제합니다.
- **구조적 속성 유도**: `TypeArena.propsOf`로 `Copy`, `Discard`, `Escape`, `Send`, `Share`와 사용 등급(`copy` / `affine` / `linear`)을 자동 유도합니다.
- **임의 폭 정수·레이아웃·효과**: `u3`, `i12` 같은 임의 폭 정수(`IntType`), `struct`/`extern`/`packed` 레이아웃, 고정 3비트 효과(`alloc`, `panic`, `block`)를 표현합니다.
- **함수 요약 및 API 잠금**: `FnSummary`(`ret`, `flow`, `rd`, `wr`, `fx`, `calls`, `init`)와 `checkApiLock`으로 `pub` 함수 요약의 호환성을 검사합니다.
