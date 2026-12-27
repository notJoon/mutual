---
tags: [mutual, 명세-결정]
status: 결정
---

- `&out`은 타입이 아니라 매개변수 방식이다. 매개변수 맨 바깥에서만 쓰고 바인딩·반환·캡처·필드는 불가.
- 초기화된 대상에 넘기면 호출 직전에 옛 값을 drop한다. 선형이거나 maybe-init이면 오류.
- 인덱스 쓰기(`o[0] := 1`)는 초기화를 증명하지 않는다.
- 초기화 없는 `mut x: T` 선언을 추가했다. 조합 실험에서 작성 실패의 45%가 이 공백이었다.
- 관용: 슬롯을 먼저 초기화한 뒤 `&mut *st`로 넘긴다.

출처: `docs/design-analysis/ownership-init.md` Q2, `docs/design-analysis/spec-decisions.md` #7, `docs/grammar.md` 규칙 20·21, 커밋 `4c31435`, `4782f83`
