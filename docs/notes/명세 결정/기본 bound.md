---
tags: [mutual, 명세-결정]
status: 결정
---

- 일반 타입 변수: `Discard + Escape`.
- 화살표 경계가 있는 변수와 `dyn`: `Discard`만. 저장하려면 `+ Escape`.
- 어느 방향으로도 하위 호환이 안 되는, 나중에 바꿀 수 없는 결정이다.
- 주의: 설계 문서 "제네릭" 절 본문은 `+ Move`까지 적는다 (v0.2 내용이 섞임).

출처: `docs/design-analysis/type-system.md` Q2, `docs/grammar.md` 규칙 24
