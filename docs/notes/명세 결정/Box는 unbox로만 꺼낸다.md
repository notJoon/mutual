---
tags: [mutual, 명세-결정]
status: 결정
---

- `*b`는 Copy 읽기·쓰기·빌림 전용이고 내용 이동은 `unbox(b)`만 된다 (규칙 29).
- "상자는 살아 있고 내용만 빈" 상태가 없다. `b.f ≡ (*b).f`.
- 이유: 암묵적 unbox는 소비와 해제를 숨긴다.

출처: `docs/design-analysis/ownership-init.md` Q6, `docs/design-analysis/spec-decisions.md` #2, 커밋 `54f7ce5`
