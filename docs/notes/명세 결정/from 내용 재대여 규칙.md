---
tags: [mutual, 명세-결정]
status: 결정
---

- `from *p`만으로 공유 뷰를 돌려줄 수 있는 것은 경로의 모든 포인터가 공유 `&`일 때뿐이다.
- `&mut`가 하나라도 끼면 `from p`를 써야 한다.
- 발단: `& &mut T`를 거친 재대여 구멍(`bo_q3h`). 명세 규칙은 이미 있었고 검사기 결함이었다 (커밋 `e15259d`).

출처: `docs/design-analysis/borrow-origin.md` Q3, `docs/design-analysis/spec-decisions.md` #8, `docs/grammar.md` 규칙 7
