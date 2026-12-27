---
tags: [mutual, 명세-결정]
status: 결정
---

- 완전성 검사는 유용성(usefulness) 기반. 정수와 `char`는 `_`가 필요하다.
- or-패턴은 같은 바인딩 문맥. `&x`/`&mut x`는 바인딩 모드. 대여 바인더와 이동 바인더 혼용 금지.
- `loop`의 타입은 `break` 값의 타입. never 타입은 없고 발산 식은 어떤 타입으로도 검사된다.
- `return`과 `?`는 가장 안쪽 함수나 람다가 대상이다.

출처: `docs/design-analysis/type-system.md` Q8, `docs/grammar.md` 규칙 10~15·30
