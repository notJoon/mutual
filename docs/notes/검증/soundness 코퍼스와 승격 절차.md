---
tags: [mutual, 검증]
status: 운영 중
---

- `tests/soundness/{must_accept,must_reject,must_output,must_trap}`.
- 반례는 `tests/known_failures/`에 등록하고 고치면 soundness로 승격한다.
- 접두사는 분석 문서의 질문 번호다: `bo_q*`(borrow-origin), `ow_q*`(ownership-init), `ty_q*`(type-system), `fc_*`(feature-composition).
- 현재 known_failures는 비어 있다 (마지막 3개 이동은 미커밋).

출처: 세션 2026-12-26, `tests/`
