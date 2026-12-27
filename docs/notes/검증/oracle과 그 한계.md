---
tags: [mutual, 검증]
status: 운영 중
---

- `mutualc oracle`: 검사기 거부를 경고로 낮추고 인터프리터로 실행해 판정을 동적으로 대조한다.
- 한계: 검사기와 NIR·lowering을 공유한다. lowering 버그는 둘 다 못 본다.
- 그래서 실행 값을 독립 기댓값이나 네이티브 출력과 비교해야 한다.

출처: `docs/design-analysis/feature-composition.md` §0·§9, 커밋 `16451bf`
