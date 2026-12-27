---
tags: [mutual, 미결]
status: 미결 (v0.2)
---

- 중첩 `with`가 같은 셀에 `&mut` 두 개를 만든다.
- 권장: 동적 busy 플래그 + abort. 선형 토큰 방식은 v0.2 선택지.
- 전제: [[콜백 가둠]].

출처: `docs/design-analysis/ownership-init.md` Q7, `docs/mutual 언어 설계 v0.1 (export).md` "열린 질문"
