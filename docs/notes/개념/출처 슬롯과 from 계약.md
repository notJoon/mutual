---
tags: [mutual, 개념]
status: 결정
---

- 매개변수마다 장소 슬롯 `p`(필드 경로 포함)와 내용 슬롯 `*p`가 있다.
- 역참조 한 번은 `p`, 두 번 이상은 `*p`에 속한다.
- 반환 가능 여부는 "모든 슬롯이 선언된 `from` 안에 있다" 하나로 정해진다.

출처: `docs/mutual 언어 설계 v0.1 (export).md` "출처 슬롯" 절, `docs/grammar.md` 규칙 7, `docs/design-analysis/borrow-origin.md` Q3
