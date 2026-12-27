---
tags: [mutual, 구현]
status: 구현됨
---

- RPO 순서 CFG. `.`의 자동 역참조를 명시적 `*`로 펼친다.
- 호출 인자 단계화, 명시적 `scope_end`와 drop.
- 뷰 지역은 SSA로 이름을 바꾼다.

출처: `docs/mutual 언어 설계 v0.1 (export).md` "입력 IR", `packages/mutual_nir/README.md`
