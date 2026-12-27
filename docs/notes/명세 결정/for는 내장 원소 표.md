---
tags: [mutual, 명세-결정]
status: 결정
---

- `for`는 슬라이스·배열 뷰(`&[T]` → `&T`, `&mut [T]` → `&mut T`)와 정수 범위만 돈다.
- 이터러블의 암묵 borrow는 없다.
- `Iterator` 디슈가링은 [[연관 타입]]이 필요해 v0.2.

출처: `docs/design-analysis/type-system.md` Q7, `docs/grammar.md` 규칙 31
