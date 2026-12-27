---
tags: [mutual, 명세-결정]
status: 결정
---

- 인자는 왼쪽부터 평가하고 값 인자는 그 자리에서 이동한다. 넘긴 뷰는 호출 시점의 접근이다.
- two-phase는 자동으로 빌린 수신자와 `mut` 함수 값에만 적용한다.
- 그래서 `v.push(v.len())`은 통과하고 `push(&mut v, v.len())`은 거부된다.
- 발단: `g(&mut p, p)`가 통과하던 평가 순서 버그.

출처: `docs/design-analysis/borrow-origin.md` Q5, `docs/grammar.md` 규칙 4·5
