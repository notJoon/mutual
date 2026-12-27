---
tags: [mutual, 미결]
status: 미결 (v0.2)
---

- `commit(tx)`처럼 성공·실패 모두 소비하는 API에 자동 정리를 붙이려면 등록 해제 규칙이 먼저 필요하다.
- `Abandon` + `defer` 통합은 v0.2.

출처: `docs/mutual 언어 설계 v0.1 (export).md` "열린 질문", `docs/morphism-oriented-programming.md` §7, `docs/design-analysis/ownership-init.md` Q3
