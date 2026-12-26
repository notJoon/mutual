# mutual_resolve

`Ast`의 모든 식별자와 경로를 정적 정의에 바인딩해 `ResolvedModule`을 생성하는 이름 해소 패키지입니다.

## 역할 및 동작
- **아이템 수집 및 스코프 해소**: 최상위·중첩 함수, 구조체, 열거형, 트레이트, `impl`, `static`, 내장 프렐류드(`Box`, `Vec`, `Option`, `Result`, `Reg`, `Mmio` 등)를 스코프에 등록하고 중복 정의나 미해소 이름을 검출합니다.
- **절(clause) 바인딩**: 함수의 `from(...)` 출처 상한은 매개변수 인덱스로, `uses(...)` 전역 목록은 `static` 정의 ID로 직접 해소합니다.
- **출력**: 하위 단계가 문자열 조회 없이 처리할 수 있도록 `ExprId`/`TypeExprId`/`PatternId`별 `Res` 테이블을 담은 `ResolvedModule`을 반환합니다.
