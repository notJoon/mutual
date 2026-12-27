---
tags: [mutual, 명세-결정]
status: 결정
---

- `==`, `<` 등은 `Eq`/`Ord` 경계가 필요하고 스칼라에만 성립한다. 사용자 instance 불가. `Ord`는 `Eq`를 포함한다.
- 산술·시프트·비트 연산은 내장 정수에만 된다. `fn add<a>(x: a, y: a) = x + y`는 거부.
- 분석 문서(Q9)의 권장안(사용자 instance 가능, `Ord ⊅ Eq`)과 다르게 정착했다.

출처: `docs/grammar.md` 규칙 27, `docs/design-analysis/type-system.md` Q9, 커밋 `78a6575`
