---
tags: [mutual, 명세-결정]
status: 결정
---

- v0.1은 구조적 drop glue만 둔다.
- drop 시점: 스코프 끝(선언 역순), `:=` 저장 직전, `&out` 호출 직전, 문장 끝의 임시값.
- RAII 가드 대신 `with(lock, k)` 람다 형태를 쓴다.
- 미결: [[defer와 사용자 소멸자]].

출처: `docs/design-analysis/ownership-init.md` Q3, `docs/mutual 언어 설계 v0.1 (export).md` "소멸"
