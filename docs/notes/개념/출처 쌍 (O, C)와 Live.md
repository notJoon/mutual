---
tags: [mutual, 개념]
status: 결정
---

- 뷰 종류 값마다 `O`(직접 가리키는 곳의 대출)와 `C`(뷰를 한 번 넘어 닿는 모든 것)를 둔다.
- 살아 있는 대출은 `Live(P) = ⋃(O[v] ∪ C[v])`.
- 내용을 `O`에 접는 1차안은 use-after-free 6종을 통과시켜 기각됐다.
- 비용: 안전한 `m = &mut r; a := 2; *m := &b`가 거부된다.

출처: `docs/design-analysis/borrow-origin.md` §0·Q1, `docs/mutual 언어 설계 v0.1 (export).md` "2단계: 출처 구성"
