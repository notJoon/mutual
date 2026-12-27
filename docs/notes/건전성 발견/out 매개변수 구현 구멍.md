---
tags: [mutual, 건전성-발견]
status: 수정됨
---

- 살아 있는 선형 값이나 Box를 `&out`으로 덮어써도 통과했다.
- `o[0] := 1`만으로 배열 전체가 초기화된 것으로 계산됐다.
- 초기화 전 재대여·재대입, `&out` 탈출.

출처: `docs/design-analysis/ownership-init.md` Q2, 커밋 `4782f83`, `95f0f79`
