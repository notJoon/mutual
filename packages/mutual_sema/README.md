# mutual_sema

`ResolvedModule`에 대해 타입 검사, 트레이트 일관성, 클로저 캡처 분석, 패턴 완전성 검사를 수행해 `TypedModule`(TIR)을 생성하는 의미 분석 패키지입니다.

## 역할 및 동작
- **Rank-1 양방향 타입 추론(`Unifier`, `Checker`)**: 제네릭 함수/타입 인스턴스화, 메서드·가변 클로저 자동 `&mut` 대출, `&mut p` 재대출, UFCS 및 호출 가능 타입(`fn_ptr`/`impl_fn`/`dyn_fn`) 구분을 검사합니다.
- **안전성·가시성 규칙 검사**: 비-`Escape` 필드의 `view type` 강제, `copy`/`linear`/`pinned` 수정자 검증, `static`의 `Share + Escape` 강제, `pub fn ... from` 비공개 구조체/필드 노출 차단, `unsafe` 블록 외부의 원시 포인터 역참조/`unsafe fn`/`extern fn` 호출 차단, 트레이트 중복 구현(coherence) 검사를 수행합니다.
- **클로저·패턴 분석**: 클로저 자유 변수의 사용 방식에 따라 `fn_shared`/`fn_mut`/`fn_once`와 뷰 캡처 여부를 결정하고, `match`의 열거형·`bool`·정수 완전성을 검사합니다.
