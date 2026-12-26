# mutual_sema

`ResolvedModule`에 대해 타입 검사, 트레이트 일관성, 클로저 캡처 분석, 패턴 완전성 검사를 수행해 `TypedModule`(TIR)을 생성하는 의미 분석 패키지입니다.

## 역할 및 동작
- **양방향 임의 랭크 타입 추론(`Unifier`, `Checker`)**: 술어적 단일화, 얕은 포섭(GHC #287: 화살표 불변, 최상위 양화자만 처리), 스콜렘화 및 스콜렘 탈출 검사를 수행합니다.
- **안전성 규칙 검사**: 비-`Escape` 필드의 `view struct` 강제, `static`의 `Escape` 강제, `unsafe` 블록 외부의 원시 포인터 역참조/`unsafe fn`/`extern fn` 호출 차단, 트레이트 중복 구현(coherence) 검사를 수행합니다.
- **클로저·패턴 분석**: 클로저 자유 변수의 사용 방식에 따라 `Fn`/`FnMut`/`FnOnce`와 뷰 캡처 여부를 결정하고, `match`의 열거형·`bool`·정수 완전성을 검사합니다.
